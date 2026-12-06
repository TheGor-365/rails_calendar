require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class InvitationDraftCompositionTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData

  setup do
    @owner = make_test_owner("compose-owner@example.test")
    @workspace, @profile, @snapshot, rows = approved_profile_for(@owner)
    @old_key = ENV["XAI_API_KEY"]
    ENV["XAI_API_KEY"] = "xai-synthetic-test-only-no-network-key"
    @draft = @workspace.invitation_draft_sessions.create!(
      creation_key: "d" * 32, title: "Repair Rails form", goal: "Restore correct form submission",
      locale: "ru", state: "ready", discovery_round: 1,
      questions: [{ "id" => "Q-1", "text" => "Which result?", "options" => ["Save", "Validate"], "multiple" => false }],
      answers: { "Q-1" => { "selected" => [], "custom" => "", "unknown" => true } })
    @payload = { "title" => "Repair Rails form", "blocks" => [{
      "id" => "R-1", "section" => "functions", "status" => "proposed",
      "human" => "Восстановить отправку формы.", "technical" => "Проверить Rails controller.",
      "evidence_ids" => ["CAP-#{rows.first.id}"]
    }, {
      "id" => "R-2", "section" => "dependencies", "status" => "unknown",
      "human" => "Уточнить симптомы у клиента.", "technical" => "Запросить сценарий воспроизведения.",
      "evidence_ids" => []
    }] }
    @service = InvitationDraft::Composition.new(owner: @owner, draft: @draft)
  end

  teardown do
    ENV["XAI_API_KEY"] = @old_key
  end

  test "one authorized call produces both documents and replays without charging" do
    seen = []
    first = nil
    assert_no_difference ["ProjectIntake.count", "ClientRequestInvitation.count"] do
      with_provider do |request|
        seen << JSON.parse(request.body)
        assert_equal "pending", @draft.reload.composition_request["status"]
        response_for(@payload)
      end.call do
        assert_difference ["AiSpendEntry.count", "InvitationDraftRevision.count"], 1 do
          first = @service.generate!(revision: @draft.lock_version, paid_consent: true)
        end
        assert_no_difference ["AiSpendEntry.count", "InvitationDraftRevision.count"] do
          assert_equal first.id, @service.generate!(revision: @draft.reload.lock_version, paid_consent: true).id
          assert_equal first.id, @service.recover!.id
        end
      end
    end
    assert_equal 1, seen.size
    input = JSON.parse(seen.first.fetch("input").last.fetch("content"))
    assert input.fetch("questions_and_answers").first.fetch("answer").fetch("unknown")
    assert_equal false, seen.first.fetch("store")
    assert_equal [], seen.first.fetch("tools")
    assert_equal @payload, first.reload.package
    assert_equal @snapshot.id, first.professional_context_snapshot_id
    assert_includes first.document_for("client"), "Уточнить симптомы"
    assert_includes first.document_for("owner"), "Запросить сценарий"
    assert_equal "applied", @draft.reload.composition_request["status"]
    assert_equal "settled", @profile.ai_spend_entries.last.status
  end

  test "authorized composition binds typed decisions and normalizes null metadata without changing legacy blocks" do
    payload = @payload.deep_dup
    payload.fetch("blocks").first["decision_kind"] = nil
    payload.fetch("blocks").second["decision_kind"] = "reproduction_evidence_v1"
    saved = nil
    with_provider do |request|
      request_body = JSON.parse(request.body)
      schema = request_body.dig("text", "format", "schema", "properties", "blocks", "items")
      assert_includes schema.fetch("required"), "decision_kind"
      assert_includes schema.dig("properties", "decision_kind", "anyOf", 0, "enum"), "reproduction_evidence_v1"
      response_for(payload)
    end.call do
      assert_difference ["AiSpendEntry.count", "InvitationDraftRevision.count"], 1 do
        saved = @service.generate!(revision: @draft.lock_version, paid_consent: true)
      end
    end
    assert_equal @payload.fetch("blocks").first, saved.package.fetch("blocks").first
    assert_equal "reproduction_evidence_v1", saved.package.fetch("blocks").second.fetch("decision_kind")
    package = InvitationDraft::Protocol::Package.new(saved.package, allowed_evidence_ids: saved.allowed_evidence_ids)
    options = InvitationDraft::DecisionCatalog.options("reproduction_evidence_v1").map do |option|
      InvitationDraft::DecisionCatalog.label(option, locale: saved.locale)
    end
    assert_equal options, package.presentation(locale: saved.locale).fetch(:blocks).second.fetch("decision_options")
    options.each do |label|
      assert_includes saved.document_for("client"), label
      assert_includes saved.document_for("owner"), label
    end
    assert_no_difference ["AiSpendEntry.count", "InvitationDraftRevision.count"] do
      assert_equal saved.id, @service.recover!.id
    end
  end

  test "missing consent, wrong owner and stale source revision do not spend" do
    other = make_test_owner("compose-other@example.test")
    assert_no_difference ["AiSpendEntry.count", "InvitationDraftRevision.count"] do
      assert_raises(InvitationDraft::Composition::Unavailable) { @service.generate!(revision: @draft.lock_version, paid_consent: false) }
      assert_raises(InvitationDraft::Composition::Unavailable) { InvitationDraft::Composition.new(owner: other, draft: @draft).recover! }
      assert_raises(InvitationDraftSession::Conflict) { @service.generate!(revision: -1, paid_consent: true) }
    end
    assert_empty @draft.reload.composition_request
  end

  test "answer changed while provider runs makes settled output stale instead of saving" do
    with_provider do |_request|
      other_tab = InvitationDraftSession.find(@draft.id)
      other_tab.save_answer!(question_id: "Q-1", answer: {
        "selected" => ["Save"], "custom" => "", "unknown" => false
      }, revision: other_tab.lock_version)
      response_for(@payload)
    end.call do
      assert_difference "AiSpendEntry.count", 1 do
        assert_no_difference "InvitationDraftRevision.count" do
          assert_raises(InvitationDraftSession::Conflict) do
            @service.generate!(revision: @draft.lock_version, paid_consent: true)
          end
        end
      end
    end
    assert_equal "stale", @draft.reload.composition_request["status"]
    assert_equal ["Save"], @draft.answers.fetch("Q-1").fetch("selected")
    assert_equal "settled", @profile.ai_spend_entries.last.status
  end

  test "uncertain provider response stays blocked and recovery is free" do
    calls = 0
    with_provider do |_request|
      calls += 1
      response_for({ "title" => "Invalid", "blocks" => [] })
    end.call do
      assert_difference "AiSpendEntry.count", 1 do
        assert_no_difference "InvitationDraftRevision.count" do
          assert_raises(InvitationDraft::Composition::Unavailable) do
            @service.generate!(revision: @draft.lock_version, paid_consent: true)
          end
          assert_nil @service.recover!
          assert_nil @service.generate!(revision: @draft.reload.lock_version, paid_consent: true)
        end
      end
    end
    assert_equal 1, calls
    assert_equal "uncertain", @profile.ai_spend_entries.last.status
    assert_equal "pending", @draft.reload.composition_request["status"]
  end

  test "recover settled but unattached result without provider calls" do
    # Simulate an interrupted process after accounting is settled, before the writer.
    real = @service.method(:recover!)
    with_provider { |_request| response_for(@payload) }.call do
      @service.stub(:recover!, nil) do
        assert_nil @service.generate!(revision: @draft.lock_version, paid_consent: true)
      end
    end
    assert_equal "pending", @draft.reload.composition_request["status"]
    assert_equal "settled", @profile.ai_spend_entries.last.status
    Net::HTTP.stub(:start, ->(*) { flunk "recovery must not call Grok" }) do
      assert_no_difference "AiSpendEntry.count" do
        assert_difference "InvitationDraftRevision.count", 1 do
          assert_equal @payload, real.call.package
        end
      end
    end
  end

  private

  def response_for(payload)
    Struct.new(:code, :body).new("200", JSON.generate(
      status: "completed", id: "compose-test-response",
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(payload) }] }],
      usage: { input_tokens: 200, output_tokens: 150, cost_in_usd_ticks: 100_000 }
    ))
  end

  def with_provider(&handler)
    http = Object.new
    http.define_singleton_method(:request) { |request| handler.call(request) }
    network = ->(*_args, **_kwargs, &block) { block.call(http) }
    ->(&body) do
      OwnerIntelligence::Grok.stub(:enabled?, true) do
        Net::HTTP.stub(:start, network, &body)
      end
    end
  end
end
