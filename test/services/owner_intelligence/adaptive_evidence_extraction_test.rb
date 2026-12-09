require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class AdaptiveEvidenceExtractionTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData
  Extraction = OwnerIntelligence::AdaptiveEvidenceExtraction
  Discovery = OwnerIntelligence::ProfessionalDiscovery
  Generation = OwnerIntelligence::AdaptiveDiscoveryGeneration

  setup do
    @owner = make_test_owner("adaptive-extraction@example.test")
    @profile = @owner.create_owner_workspace!.create_professional_profile!
    @discovery = Discovery.new(owner: @owner, profile: @profile)
    current = @discovery.read
    row = @discovery.start_adaptive!(source_digest: current.fetch("source_digest"),
      base_revision: 0, locale: "en", confirmation: true)
    @digest = row.source_digest
    packet = @discovery.adaptive_provider_context!(source_digest: @digest, base_revision: row.version)
    target = JSON.parse(packet.fetch("input")).fetch("targets").find { |item| item["criterion_id"] == "identity:professions" }
    row = @discovery.append_adaptive_round!(source_digest: @digest, base_revision: row.version,
      proposal: { "questions" => [{ "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which professions?", "multiple" => true, "options" => ["Photography", "Tailoring"], "source_ids" => [] }] })
    @row = @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: row.version,
      question_id: "Q-1", selected: ["O-1"], note: "Portrait photography")
    @service = Extraction.new(owner: @owner, profile: @profile)
    @old_key = ENV["XAI_API_KEY"]
    ENV["XAI_API_KEY"] = "xai-synthetic-test-only-no-network-key"
  end

  teardown do
    ENV["XAI_API_KEY"] = @old_key
  end

  def args
    { source_digest: @digest, base_revision: @row.version, question_ids: ["Q-1"] }
  end

  def proposal
    { "candidates" => [], "entities" => [{ "kind" => "profession", "label" => "Photographer", "source_ids" => ["Q-1"] }] }
  end

  def mock_provider(result, requests, before_response: nil)
    response = Struct.new(:code, :body).new("200", JSON.generate(
      status: "completed", id: "response-extraction-fictional",
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(result) }] }],
      usage: { cost_in_usd_ticks: 100_000, input_tokens: 100, output_tokens: 50 }))
    http = Object.new
    http.define_singleton_method(:request) do |req|
      requests << JSON.parse(req.body)
      before_response&.call
      response
    end
    Extraction.stub(:enabled?, true) do
      Net::HTTP.stub(:start, ->(*_args, **_kwargs, &block) { block.call(http) }) { yield }
    end
  end

  test "preflight is free and disabled provider or missing consent cannot charge" do
    requests = []
    assert_no_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count", "IntakeAiQuota.sum(:call_count)"] do
      Extraction.stub(:enabled?, false) do
        assert_equal "provider_off", @service.attempt_state(**args)
        assert_raises(Extraction::Unavailable) { @service.extract!(**args, paid_consent: true) }
      end
      mock_provider(proposal, requests) do
        assert_equal "available", @service.attempt_state(**args)
        assert_raises(Extraction::Unavailable) { @service.extract!(**args, paid_consent: "true") }
        assert_raises(Discovery::Invalid) { @service.extract!(**args.merge(question_ids: ["Q-999"]), paid_consent: true) }
      end
    end
    assert_empty requests
  end

  test "exact extraction replay and recovery are free and proposals do not register entities" do
    requests = []
    preview = nil
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
      mock_provider(proposal, requests) do
        assert_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"], 1 do
          preview = @service.extract!(**args, paid_consent: true)
          assert_equal "proposed", preview.fetch("entity_proposals").sole.fetch("state")
          assert_equal preview, @service.extract!(**args, paid_consent: true)
        end
      end
      Extraction.stub(:enabled?, false) do
        Net::HTTP.stub(:start, ->(*) { flunk "Recovery must not call provider" }) do
          assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
            assert_equal "recoverable", @service.attempt_state(**args)
            assert_equal preview, Extraction.new(owner: @owner, profile: @profile).recover!(**args)
          end
        end
      end
    end
    assert_equal 1, requests.size
    assert_equal false, requests.first.fetch("store")
    assert_equal [], requests.first.fetch("tools")
    assert_equal Extraction::VERSION, requests.first.dig("text", "format", "name")
    assert_includes requests.first.dig("input", 1, "content"), "Portrait photography"
    entry = @profile.ai_spend_entries.sole
    assert_equal "settled", entry.status
    assert_equal 100_000, entry.charged_ticks
    refute entry.result.key?("input")
    assert_empty @discovery.read.dig("plan", "entities")
    assert_equal "draft", @profile.reload.onboarding_state
  end

  test "invalid semantic proposal retains actual cost but is not recoverable" do
    requests = []
    bad = proposal
    bad.fetch("entities").first["source_ids"] = ["Q-999"]
    mock_provider(bad, requests) do
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        2.times { assert_raises(Extraction::Unavailable) { @service.extract!(**args, paid_consent: true) } }
        assert_equal "invalid_result", @service.attempt_state(**args)
        assert_raises(Extraction::Unavailable) { @service.recover!(**args) }
      end
    end
    assert_equal 1, requests.size
    entry = @profile.ai_spend_entries.sole
    assert_equal "settled", entry.status
    assert_equal 100_000, entry.charged_ticks
    refute entry.result.key?("proposal")
  end

  test "answer correction during provider call retains charge and blocks stale preview" do
    requests = []
    mutate = -> { @discovery.save_adaptive_answer!(source_digest: @digest, base_revision: @row.version,
      question_id: "Q-1", selected: ["O-2"], note: "") }
    mock_provider(proposal, requests, before_response: mutate) do
      assert_raises(Discovery::Conflict) { @service.extract!(**args, paid_consent: true) }
    end
    assert_equal "settled", @profile.ai_spend_entries.sole.status
    assert_equal "stale", @service.attempt_state(**args)
    assert_raises(Discovery::Conflict) { @service.recover!(**args) }
    assert_equal ["O-2"], @discovery.read.dig("plan", "answers", "Q-1", "selected")
    assert_empty @discovery.read.dig("plan", "entities")
  end

  test "ambiguous transport blocks both V2 paid operations without retry" do
    calls = 0
    Extraction.stub(:enabled?, true) do
      Net::HTTP.stub(:start, ->(*_args, **_kwargs) { calls += 1; raise Timeout::Error }) do
        2.times { assert_raises(Extraction::Unavailable) { @service.extract!(**args, paid_consent: true) } }
        assert_equal "uncertain", @service.attempt_state(**args)
        gen = Generation.new(owner: @owner, profile: @profile)
        Generation.stub(:enabled?, true) do
          assert_raises(Generation::Unavailable) do
            gen.generate!(**args.except(:question_ids), locale: "en", paid_consent: true)
          end
        end
      end
    end
    assert_equal 1, calls
    assert_equal "uncertain", @profile.ai_spend_entries.sole.status
  end

  test "uncertain question operation blocks new extraction without reserve" do
    entry, = AiSpendLedger.reserve!(professional_profile: @profile, operation: Generation::VERSION,
      model: OwnerIntelligence::Grok::MODEL, request_digest: "a" * 64)
    AiSpendLedger.uncertain!(entry: entry)
    mock_provider(proposal, []) do
      assert_equal "blocked", @service.attempt_state(**args)
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
        assert_raises(Extraction::Unavailable) { @service.extract!(**args, paid_consent: true) }
      end
    end
  end

  test "foreign owner cannot recover another profile extraction" do
    assert_raises(ActiveRecord::RecordNotFound) do
      Extraction.new(owner: make_test_owner("foreign-extraction@example.test"), profile: @profile)
    end
  end
end
