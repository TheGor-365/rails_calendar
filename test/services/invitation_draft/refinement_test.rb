require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class InvitationDraftRefinementTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData

  setup do
    @owner = make_test_owner("refine-owner@example.test")
    @workspace, @profile, = approved_profile_for(@owner)
    @old_key = ENV["XAI_API_KEY"]
    ENV["XAI_API_KEY"] = "xai-synthetic-test-only-no-network-key"
    @draft = @workspace.invitation_draft_sessions.create!(
      creation_key: "e" * 32, title: "Repair Rails form", goal: "Restore correct form submission",
      locale: "ru", state: "ready", discovery_round: 1)
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace, allow_private_classifications: true)
    @payload = { "title" => "Repair Rails form", "blocks" => [
      { "id" => "R-1", "section" => "functions", "status" => "proposed", "human" => "Починить форму.",
        "technical" => "Проверить Rails controller.", "evidence_ids" => context.evidence_ids.take(1) },
      { "id" => "R-2", "section" => "dependencies", "status" => "unknown", "human" => "Уточнить симптомы.",
        "technical" => "Запросить сценарий воспроизведения.", "evidence_ids" => [] }] }
    @base = InvitationDraft::RevisionWriter.persist!(draft: @draft, revision: @draft.lock_version,
      context: context, payload: @payload)
    @candidate = Marshal.load(Marshal.dump(@payload))
    @candidate["blocks"].first["technical"] = "Проверить Rails controller и Turbo."
    @candidate["blocks"].first["human"] = "Починить форму и её обновление."
    @service = InvitationDraft::Refinement.new(owner: @owner, draft: @draft)
  end

  teardown do
    ENV["XAI_API_KEY"] = @old_key
  end

  test "candidate changes only selected block and explicit apply creates paired revision without spend" do
    candidate = nil
    original = @base.document_for("client")
    with_provider(@candidate) do |calls|
      assert_difference "AiSpendEntry.count", 1 do
        assert_no_difference "InvitationDraftRevision.count" do
          candidate = generate
          assert_equal ["R-1"], candidate.fetch(:changes).map { |change| change.fetch("id") }
          assert_equal @payload["blocks"].first, candidate.fetch(:changes).first.fetch("before")
          assert_equal @candidate["blocks"].first, candidate.fetch(:changes).first.fetch("after")
          assert_includes candidate.fetch(:documents).fetch("owner"), "Turbo"
          assert_equal candidate, @service.candidate!
          assert_equal candidate, generate
          assert_raises(InvitationDraftSession::Conflict) { generate(instruction: "Different edit") }
        end
      end
      assert_equal 1, calls.size
      input = JSON.parse(calls.first.fetch("input").last.fetch("content"))
      assert_equal ["R-1"], input.fetch("selected_ids")
      assert_equal @payload, input.fetch("base_package")
    end
    assert_no_difference "AiSpendEntry.count" do
      assert_no_difference "InvitationDraftRevision.count" do
        assert_raises(InvitationDraftSession::Conflict) do
          @service.apply!(revision: @draft.reload.lock_version, candidate_digest: "f" * 64)
        end
      end
      assert_difference "InvitationDraftRevision.count", 1 do
        row = @service.apply!(revision: @draft.reload.lock_version, candidate_digest: candidate.fetch(:candidate_digest))
        assert_equal 2, row.number
        assert_equal @candidate, row.package
        assert_equal @payload["blocks"].last, row.package.fetch("blocks").last
        assert_equal candidate.fetch(:documents).fetch("client"), row.document_for("client")
        assert_equal candidate.fetch(:documents).fetch("owner"), row.document_for("owner")
        assert_equal row.id, @service.apply!(revision: @draft.reload.lock_version,
          candidate_digest: candidate.fetch(:candidate_digest)).id
      end
    end
    assert_equal original, @base.reload.document_for("client")
    assert_equal "applied", @draft.reload.refinement_request["status"]
    assert_no_difference "AiSpendEntry.count" do
      current = InvitationDraft::Composition.new(owner: @owner, draft: @draft).generate!(
        revision: @draft.lock_version, paid_consent: true)
      assert_equal 2, current.number
    end
  end

  test "provider cannot modify unselected blocks or change package shape" do
    invalid = Marshal.load(Marshal.dump(@candidate))
    invalid["blocks"].last["status"] = "known"
    with_provider(invalid) do |calls|
      assert_no_difference "InvitationDraftRevision.count" do
        assert_raises(InvitationDraft::Refinement::Unavailable) { generate }
        assert_nil @service.candidate!
        assert_nil generate
      end
      assert_equal 1, calls.size
    end
    assert_equal "uncertain", @profile.ai_spend_entries.last.status
    assert_equal @payload, @base.reload.package
  end

  test "discard does not write files or release a charge and exact regeneration is cached" do
    with_provider(@candidate) do |calls|
      first = generate
      assert_no_difference ["AiSpendEntry.count", "InvitationDraftRevision.count"] do
        @service.discard!(revision: @draft.reload.lock_version)
        assert_nil @service.candidate!
        assert_raises(InvitationDraftSession::Conflict) do
          @service.apply!(revision: @draft.reload.lock_version, candidate_digest: first.fetch(:candidate_digest))
        end
        assert_equal first, generate
      end
      assert_equal 1, calls.size
    end
  end

  test "stale base or missing authorization cannot spend, foreign owner cannot inspect" do
    other = make_test_owner("refine-other@example.test")
    assert_no_difference ["AiSpendEntry.count", "InvitationDraftRevision.count"] do
      assert_raises(InvitationDraft::Refinement::Unavailable) { generate(paid_consent: false) }
      assert_raises(InvitationDraftSession::Conflict) { generate(base_digest: "f" * 64) }
      assert_raises(InvitationDraftSession::Invalid) { generate(block_ids: ["R-999"]) }
      assert_raises(InvitationDraft::Refinement::Unavailable) do
        InvitationDraft::Refinement.new(owner: other, draft: @draft).candidate!
      end
    end
  end

  test "concurrent task update invalidates a candidate and leaves history unchanged" do
    with_provider(@candidate) do
      candidate = generate
      @draft.reload.update!(goal: "Restore form submission and update the UI")
      assert_no_difference "InvitationDraftRevision.count" do
        assert_raises(InvitationDraftSession::Conflict) do
          @service.apply!(revision: @draft.reload.lock_version, candidate_digest: candidate.fetch(:candidate_digest))
        end
      end
    end
    assert_equal @payload, @base.reload.package
  end

  test "late discarded response cannot replace the newer candidate" do
    first = Marshal.load(Marshal.dump(@candidate))
    second = Marshal.load(Marshal.dump(@candidate))
    second["blocks"].first["technical"] = "Проверить Rails controller и PostgreSQL."
    second["blocks"].first["human"] = "Починить сохранение формы."
    calls = 0
    newer = nil
    handler = lambda do |_request|
      calls += 1
      if calls == 1
        @service.discard!(revision: @draft.reload.lock_version)
        newer = generate(instruction: "Проверить PostgreSQL")
        payload = first
      else
        payload = second
      end
      Struct.new(:code, :body).new("200", JSON.generate(
        status: "completed", id: "late-refine-#{calls}",
        output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(payload) }] }],
        usage: { input_tokens: 200, output_tokens: 150, cost_in_usd_ticks: 100_000 }
      ))
    end
    http = Object.new
    http.define_singleton_method(:request) { |request| handler.call(request) }
    network = ->(*_args, **_kwargs, &block) { block.call(http) }
    OwnerIntelligence::Grok.stub(:enabled?, true) do
      Net::HTTP.stub(:start, network) do
        assert_difference "AiSpendEntry.count", 2 do
          assert_no_difference "InvitationDraftRevision.count" do
            assert_nil generate
          end
        end
      end
    end
    assert_equal 2, calls
    assert_equal newer, @service.candidate!
    assert_includes newer.fetch(:documents).fetch("owner"), "PostgreSQL"
    assert_equal @payload, @base.reload.package
    assert_equal 2, @draft.ai_spend_entries.where(status: "settled").count
  end

  private

  def generate(**overrides)
    @service.generate!(**{ revision: @draft.reload.lock_version, base_number: @base.number,
      base_digest: @base.package_digest, block_ids: ["R-1"],
      instruction: "Добавить проверку Turbo", paid_consent: true }.merge(overrides))
  end

  def with_provider(payload)
    calls = []
    response = Struct.new(:code, :body).new("200", JSON.generate(
      status: "completed", id: "refine-test-response",
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(payload) }] }],
      usage: { input_tokens: 200, output_tokens: 150, cost_in_usd_ticks: 100_000 }
    ))
    http = Object.new
    http.define_singleton_method(:request) do |request|
      calls << JSON.parse(request.body)
      response
    end
    network = ->(*_args, **_kwargs, &block) { block.call(http) }
    OwnerIntelligence::Grok.stub(:enabled?, true) do
      Net::HTTP.stub(:start, network) { yield calls }
    end
  end
end
