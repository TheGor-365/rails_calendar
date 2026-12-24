require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class AdaptiveDiscoveryGenerationTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData
  Generation = OwnerIntelligence::AdaptiveDiscoveryGeneration
  Discovery = OwnerIntelligence::ProfessionalDiscovery

  setup do
    @owner = make_test_owner("adaptive-generation@example.test")
    @profile = @owner.create_owner_workspace!.create_professional_profile!
    @discovery = Discovery.new(owner: @owner, profile: @profile)
    @service = Generation.new(owner: @owner, profile: @profile)
    @discovery.start_adaptive!(**arguments.except(:paid_consent), confirmation: true)
    @old_key = ENV["XAI_API_KEY"]
    ENV["XAI_API_KEY"] = "xai-synthetic-test-only-no-network-key"
  end

  teardown do
    ENV["XAI_API_KEY"] = @old_key
  end

  def arguments
    current = @discovery.read
    { source_digest: current.fetch("source_digest"), base_revision: current.fetch("revision"),
      locale: "en", paid_consent: true }
  end

  def proposal
    packet = @discovery.adaptive_provider_context!(**arguments.except(:locale, :paid_consent))
    target = JSON.parse(packet.fetch("input")).fetch("targets").first
    { "questions" => [{ "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
      "text" => "Which professional fields do you work in?",
      "options" => ["Photography", "Tailoring"], "multiple" => true, "source_ids" => [] }] }
  end

  def mock_provider(result, requests, before_response: nil)
    response = Struct.new(:code, :body).new("200", JSON.generate(
      status: "completed", id: "response-fictional",
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(result) }] }],
      usage: { cost_in_usd_ticks: 100_000, input_tokens: 100, output_tokens: 50 }))
    http = Object.new
    http.define_singleton_method(:request) do |req|
      requests << JSON.parse(req.body)
      before_response&.call
      response
    end
    Generation.stub(:enabled?, true) do
      Net::HTTP.stub(:start, ->(*_args, **_kwargs, &block) { block.call(http) }) { yield }
    end
  end

  test "provider off and nonboolean consent do not reserve" do
    requests = []
    assert_no_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count", "IntakeAiQuota.sum(:call_count)"] do
      Generation.stub(:enabled?, false) { assert_raises(Generation::Unavailable) { @service.generate!(**arguments) } }
      mock_provider(proposal, requests) do
        assert_raises(Generation::Unavailable) { @service.generate!(**arguments.merge(paid_consent: "true")) }
      end
    end
    assert_empty requests
  end

  test "one round is charged and attached only once and unanswered round cannot spend" do
    requests = []
    args = arguments
    mock_provider(proposal, requests) do
      assert_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count", "IntakeAiQuota.sum(:call_count)"], 1 do
        row = @service.generate!(**args)
        assert_equal "Photography", row.payload.fetch("questions").first.fetch("options").first.fetch("label")
        assert_equal "guided_discovery_v2", row.payload.fetch("version")
      end
      assert_no_difference "AiSpendEntry.count" do
        assert_raises(Discovery::Conflict) { @service.generate!(**args) }
        assert_raises(Discovery::Invalid) { @service.generate!(**arguments) }
      end
    end
    assert_equal 1, requests.size
    assert_equal [], requests.first.fetch("tools")
    assert_equal false, requests.first.fetch("store")
    assert_equal Generation::VERSION, requests.first.dig("text", "format", "name")
    context = JSON.parse(requests.first.fetch("input").last.fetch("content"))
    assert_equal GuidedDiscovery::ChoiceCardinality::VERSION, context.fetch("choice_policy_version")
    assert_equal "multiple", context.fetch("targets").first.fetch("choice_cardinality")
    assert_equal GuidedDiscovery::QuestionNovelty::VERSION, context.fetch("question_novelty_version")
    assert_empty context.fetch("prior_questions")
    entry = @profile.ai_spend_entries.sole
    assert_equal "settled", entry.status
    assert_equal 100_000, entry.charged_ticks
    assert_equal GuidedDiscovery::QuestionProbePolicy::VERSION, entry.result.dig("binding", "semantic_probe_policy_version")
    assert_equal GuidedDiscovery::QuestionDepthPolicy::VERSION, entry.result.dig("binding", "question_depth_policy_version")
    refute entry.result.key?("input")
    assert_equal "draft", @profile.reload.onboarding_state
  end

  test "unpresented source is rejected and uncertain charge blocks new requests" do
    requests = []
    bad = proposal
    bad.fetch("questions").first["source_ids"] = ["foreign"]
    mock_provider(bad, requests) do
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        2.times { assert_raises(Generation::Unavailable) { @service.generate!(**arguments) } }
        refute @service.available?(**arguments.except(:paid_consent))
      end
    end
    assert_equal 1, requests.size
    assert_equal "uncertain", @profile.ai_spend_entries.sole.status
  end

  test "wrong inventory cardinality settles actual charge and cannot attach or rebill" do
    requests = []
    bad = proposal
    bad.fetch("questions").first["multiple"] = false
    args = arguments
    mock_provider(bad, requests) do
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        assert_difference "AiSpendEntry.count", 1 do
          assert_raises(Generation::Unavailable) { @service.generate!(**args) }
          assert_raises(Generation::Unavailable) { @service.generate!(**args) }
        end
      end
      refute @service.available?(**args.except(:paid_consent))
      refute @service.recoverable?(**args.except(:paid_consent))
    end
    assert_equal 1, requests.size
    entry = @profile.ai_spend_entries.sole
    assert_equal "settled", entry.status
    assert_equal 100_000, entry.charged_ticks
    assert_equal "invalid_result", entry.result.fetch("outcome")
    assert_equal "choice_cardinality_mismatch", entry.result.fetch("reason_code")
    refute entry.result.key?("proposal")
  end

  test "predecessor settled result remains recoverable without a new charge or changing choices" do
    args = arguments
    recovery = args.except(:paid_consent)
    legacy = @service.send(:prepare, **recovery, legacy: true)
    current = @service.send(:prepare, **recovery)
    assert_equal legacy.fetch(:fingerprint), current.fetch(:legacy_fingerprint)
    refute_equal legacy.fetch(:fingerprint), current.fetch(:fingerprint)
    assert_equal legacy.fetch(:packet).fetch("input"), legacy.fetch(:input)
    refute legacy.fetch(:binding).key?("choice_policy_version")
    old_proposal = proposal
    old_proposal.fetch("questions").first["multiple"] = false
    entry, fresh = AiSpendLedger.reserve!(professional_profile: @profile, operation: Generation::VERSION,
      model: OwnerIntelligence::Grok::MODEL, request_digest: legacy.fetch(:fingerprint))
    assert fresh
    AiSpendLedger.settle!(entry: entry, response: { "id" => "legacy-fictional",
      "usage" => { "cost_in_usd_ticks" => 100_000, "input_tokens" => 100, "output_tokens" => 50 } },
      result: { "binding" => legacy.fetch(:binding), "proposal" => old_proposal })
    Net::HTTP.stub(:start, ->(*) { flunk "Legacy result must not call provider" }) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
        Generation.stub(:enabled?, true) do
          refute @service.available?(**recovery)
          assert_raises(Generation::Unavailable) { @service.generate!(**args) }
        end
        Generation.stub(:enabled?, false) do
          assert @service.recoverable?(**recovery)
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            row = @service.recover!(**recovery)
            assert_equal false, row.payload.fetch("questions").first.fetch("multiple")
          end
        end
      end
    end
  end

  test "novelty context budget failure is unavailable without reservation or provider call" do
    args = arguments
    policy = GuidedDiscovery::QuestionNovelty
    policy.stub(:provider_input, ->(*_args, **_kwargs) { raise policy::Invalid, "Question context exceeds input budget" }) do
      Generation.stub(:enabled?, true) do
        Net::HTTP.stub(:start, ->(*) { flunk "Preflight failure must not call provider" }) do
          assert_no_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count", "IntakeAiQuota.sum(:call_count)"] do
            refute @service.available?(**args.except(:paid_consent))
            refute @service.recoverable?(**args.except(:paid_consent))
            assert_raises(Generation::Unavailable) { @service.generate!(**args) }
          end
        end
      end
    end
  end

  test "normalized duplicate choices settle once and never attach" do
    requests = []
    bad = proposal
    bad.fetch("questions").first["options"] = ["Portrait photography", "Portrait  photography"]
    args = arguments
    mock_provider(bad, requests) do
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        assert_difference "AiSpendEntry.count", 1 do
          2.times { assert_raises(Generation::Unavailable) { @service.generate!(**args) } }
        end
      end
      refute @service.available?(**args.except(:paid_consent))
      refute @service.recoverable?(**args.except(:paid_consent))
    end
    assert_equal 1, requests.size
    entry = @profile.ai_spend_entries.sole
    assert_equal "settled", entry.status
    assert_equal 100_000, entry.charged_ticks
    assert_equal "normalized_question_or_choice_duplicate", entry.result.fetch("reason_code")
    refute entry.result.key?("proposal")
  end

  test "cardinality predecessor stays recoverable without novelty revalidation or new spend" do
    args = arguments
    recovery = args.except(:paid_consent)
    prior = @service.send(:prepare, **recovery, novelty: false)
    current = @service.send(:prepare, **recovery)
    assert_includes current.fetch(:previous_fingerprints), prior.fetch(:fingerprint)
    refute_equal prior.fetch(:fingerprint), current.fetch(:fingerprint)
    refute prior.fetch(:binding).key?("novelty_policy_version")
    old_proposal = proposal
    old_proposal.fetch("questions").first["options"] = ["Portrait photography", "Portrait  photography"]
    entry, fresh = AiSpendLedger.reserve!(professional_profile: @profile, operation: Generation::VERSION,
      model: OwnerIntelligence::Grok::MODEL, request_digest: prior.fetch(:fingerprint))
    assert fresh
    AiSpendLedger.settle!(entry: entry, response: { "id" => "cardinality-fictional",
      "usage" => { "cost_in_usd_ticks" => 100_000, "input_tokens" => 100, "output_tokens" => 50 } },
      result: { "binding" => prior.fetch(:binding), "proposal" => old_proposal })
    Net::HTTP.stub(:start, ->(*) { flunk "Predecessor result must not call provider" }) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
        Generation.stub(:enabled?, true) do
          refute @service.available?(**recovery)
          assert_raises(Generation::Unavailable) { @service.generate!(**args) }
        end
        Generation.stub(:enabled?, false) do
          assert @service.recoverable?(**recovery)
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            row = @service.recover!(**recovery)
            assert_equal old_proposal.fetch("questions").first.fetch("options"),
              row.payload.fetch("questions").first.fetch("options").map { |option| option.fetch("label") }
          end
        end
      end
    end
  end

  test "binary inventory proposal settles once without attachment or recovery" do
    args = arguments
    bad = proposal
    bad.fetch("questions").first["options"] = ["Yes", "No"]
    requests = []
    mock_provider(bad, requests) do
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        assert_difference "AiSpendEntry.count", 1 do
          2.times { assert_raises(Generation::Unavailable) { @service.generate!(**args) } }
        end
      end
      refute @service.available?(**args.except(:paid_consent))
      refute @service.recoverable?(**args.except(:paid_consent))
    end
    assert_equal 1, requests.size
    entry = @profile.ai_spend_entries.sole
    assert_equal "settled", entry.status
    assert_equal 100_000, entry.charged_ticks
    assert_equal "semantic_probe_rejected", entry.result.fetch("reason_code")
    refute entry.result.key?("proposal")
  end

  test "novelty predecessor is recovered under its original contract without rebilling" do
    args = arguments
    recovery = args.except(:paid_consent)
    prior = @service.send(:prepare, **recovery, semantic: false)
    current = @service.send(:prepare, **recovery)
    assert_includes current.fetch(:previous_fingerprints), prior.fetch(:fingerprint)
    refute_equal current.fetch(:fingerprint), prior.fetch(:fingerprint)
    refute prior.fetch(:binding).key?("semantic_probe_policy_version")
    old_proposal = proposal
    old_proposal.fetch("questions").first["options"] = ["Yes", "No"]
    entry, fresh = AiSpendLedger.reserve!(professional_profile: @profile, operation: Generation::VERSION,
      model: OwnerIntelligence::Grok::MODEL, request_digest: prior.fetch(:fingerprint))
    assert fresh
    AiSpendLedger.settle!(entry: entry, response: { "id" => "novelty-fictional",
      "usage" => { "cost_in_usd_ticks" => 100_000, "input_tokens" => 100, "output_tokens" => 50 } },
      result: { "binding" => prior.fetch(:binding), "proposal" => old_proposal })
    Net::HTTP.stub(:start, ->(*) { flunk "Historical recovery must not call provider" }) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
        Generation.stub(:enabled?, true) do
          refute @service.available?(**recovery)
          assert_raises(Generation::Unavailable) { @service.generate!(**args) }
        end
        Generation.stub(:enabled?, false) do
          assert @service.recoverable?(**recovery)
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            row = @service.recover!(**recovery)
            assert_equal ["Yes", "No"], row.payload.fetch("questions").first.fetch("options").map { |option| option.fetch("label") }
          end
        end
      end
    end
  end

  test "generic inventory filler settles once and cannot attach or be charged again" do
    args = arguments
    bad = proposal
    bad.fetch("questions").first["options"] = ["Yes", "No", "Not sure"]
    requests = []
    mock_provider(bad, requests) do
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        assert_difference "AiSpendEntry.count", 1 do
          2.times { assert_raises(Generation::Unavailable) { @service.generate!(**args) } }
        end
      end
      refute @service.available?(**args.except(:paid_consent))
      refute @service.recoverable?(**args.except(:paid_consent))
    end
    assert_equal 1, requests.size
    entry = @profile.ai_spend_entries.sole
    assert_equal "settled", entry.status
    assert_equal 100_000, entry.charged_ticks
    assert_equal "question_depth_rejected", entry.result.fetch("reason_code")
    refute entry.result.key?("proposal")
  end

  test "probe predecessor is recovered exactly without new depth checks or spend" do
    args = arguments
    recovery = args.except(:paid_consent)
    prior = @service.send(:prepare, **recovery, depth: false)
    current = @service.send(:prepare, **recovery)
    assert_includes current.fetch(:previous_fingerprints), prior.fetch(:fingerprint)
    refute prior.fetch(:binding).key?("question_depth_policy_version")
    old_proposal = proposal
    old_proposal.fetch("questions").first["options"] = ["Yes", "No", "Not sure"]
    entry, fresh = AiSpendLedger.reserve!(professional_profile: @profile, operation: Generation::VERSION,
      model: OwnerIntelligence::Grok::MODEL, request_digest: prior.fetch(:fingerprint))
    assert fresh
    AiSpendLedger.settle!(entry: entry, response: { "id" => "probe-fictional",
      "usage" => { "cost_in_usd_ticks" => 100_000, "input_tokens" => 100, "output_tokens" => 50 } },
      result: { "binding" => prior.fetch(:binding), "proposal" => old_proposal })
    Net::HTTP.stub(:start, ->(*) { flunk "Historical recovery must not call provider" }) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
        Generation.stub(:enabled?, true) do
          refute @service.available?(**recovery)
          assert_raises(Generation::Unavailable) { @service.generate!(**args) }
        end
        Generation.stub(:enabled?, false) do
          assert @service.recoverable?(**recovery)
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            row = @service.recover!(**recovery)
            assert_equal ["Yes", "No", "Not sure"], row.payload.fetch("questions").first.fetch("options").map { |option| option.fetch("label") }
          end
        end
      end
    end
  end

  test "source drift after a valid response preserves charge without attaching" do
    requests = []
    args = arguments
    mutate = -> { @profile.owner_interview_answers.create!(section_key: "A", selected_options: ["other"], notes: "New source") }
    mock_provider(proposal, requests, before_response: mutate) do
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        assert_raises(Discovery::Conflict) { @service.generate!(**args) }
      end
    end
    assert_equal 1, requests.size
    assert_equal "settled", @profile.ai_spend_entries.sole.status
    refute @service.recoverable?(**args.except(:paid_consent))
  end

  test "settled unattached exact result recovers free with provider disabled" do
    requests = []
    args = arguments
    adapter = @service.instance_variable_get(:@discovery)
    mock_provider(proposal, requests) do
      adapter.stub(:append_adaptive_round!, ->(**_) { raise Discovery::Conflict, "Interrupted" }) do
        assert_raises(Discovery::Conflict) { @service.generate!(**args) }
      end
    end
    assert_equal "settled", @profile.ai_spend_entries.sole.status
    recovery = args.except(:paid_consent)
    Generation.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Recovery must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
          assert @service.recoverable?(**recovery)
          refute @service.recoverable?(**recovery.merge(locale: "ru"))
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            assert_equal args.fetch(:base_revision) + 1, @service.recover!(**recovery).version
          end
          refute @service.recoverable?(**recovery)
        end
      end
    end
    assert_equal 1, requests.size
  end

  test "empty valid batch records attempted gaps without declaring completion" do
    requests = []
    mock_provider({ "questions" => [] }, requests) do
      row = @service.generate!(**arguments)
      assert_empty row.payload.fetch("questions")
      assert row.payload.fetch("attempted_keys").any?
      refute @discovery.read.dig("progress", "generation_complete")
    end
    assert_equal 1, requests.size
  end

  test "another owner cannot construct adapter for this profile" do
    foreign = make_test_owner("foreign-adaptive@example.test")
    assert_raises(ActiveRecord::RecordNotFound) { Generation.new(owner: foreign, profile: @profile) }
  end
end
