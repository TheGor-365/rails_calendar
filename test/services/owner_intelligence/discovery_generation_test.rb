require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class ProfessionalDiscoveryGenerationTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData
  Generation = OwnerIntelligence::DiscoveryGeneration
  Discovery = OwnerIntelligence::ProfessionalDiscovery

  setup do
    owner = make_test_owner("discovery-generation@example.test")
    @profile = owner.create_owner_workspace!.create_professional_profile!
    @service = Generation.new(owner: owner, profile: @profile)
    @discovery = Discovery.new(owner: owner, profile: @profile)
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
    { "questions" => [{ "text" => "Which professional fields do you work in?",
      "options" => ["Photography", "Software engineering"], "multiple" => true, "source_ids" => [] }] }
  end

  def mock_provider(result, requests, before_response: nil)
    response = Struct.new(:code, :body).new("200", JSON.generate(
      status: "completed", id: "response-fictional",
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(result) }] }],
      usage: { cost_in_usd_ticks: 100_000, input_tokens: 100, output_tokens: 50 }
    ))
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

  test "paid activation requires separate cost continuity approval" do
    keys = %w[RC_PROFILE_DISCOVERY_PAID_ENABLED RC_PROFILE_DISCOVERY_COST_CONTINUITY_APPROVED]
    previous = keys.to_h { |key| [key, ENV[key]] }
    ENV[keys.first] = "true"
    ENV.delete(keys.last)
    OwnerIntelligence::Grok.stub(:enabled?, true) do
      refute Generation.enabled?
      ENV[keys.last] = "true"
      assert Generation.enabled?
    end
  ensure
    previous&.each { |key, value| ENV[key] = value }
  end

  test "provider off and missing explicit consent do not reserve or write" do
    requests = []
    assert_no_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count"] do
      Generation.stub(:enabled?, false) do
        assert_raises(Generation::Unavailable) { @service.generate!(**arguments) }
      end
      mock_provider(proposal, requests) do
        assert_raises(Generation::Unavailable) { @service.generate!(**arguments.merge(paid_consent: "true")) }
      end
    end
    assert_empty requests
  end

  test "one mock round persists validated cards and exact replay does not bill" do
    requests = []
    args = arguments
    mock_provider(proposal, requests) do
      assert_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count"], 1 do
        row = @service.generate!(**args)
        assert_equal 1, row.version
        assert_equal "Photography", row.payload.fetch("questions").first.fetch("options").first.fetch("label")
        assert_raises(Discovery::Conflict) { @service.generate!(**args) }
      end
    end
    assert_equal 1, requests.size
    assert_equal [], requests.first.fetch("tools")
    assert_equal false, requests.first.fetch("store")
    assert_equal "settled", @profile.ai_spend_entries.sole.status
    assert_equal "draft", @profile.reload.onboarding_state
  end

  test "invalid model output is not persisted and uncertain charge is not retried" do
    requests = []
    bad = proposal
    bad["questions"].first["source_ids"] = ["foreign"]
    mock_provider(bad, requests) do
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        2.times { assert_raises(Generation::Unavailable) { @service.generate!(**arguments) } }
      end
    end
    assert_equal 1, requests.size
    assert_equal "uncertain", @profile.ai_spend_entries.sole.status
  end

  test "source changed during provider response preserves charge but denies attachment" do
    requests = []
    mutate = -> { @profile.owner_interview_answers.create!(section_key: "A", selected_options: ["other"], notes: "New legacy source") }
    args = arguments
    mock_provider(proposal, requests, before_response: mutate) do
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        assert_raises(Discovery::Conflict) { @service.generate!(**args) }
      end
    end
    assert_equal "settled", @profile.ai_spend_entries.sole.status
    assert_equal 1, requests.size
  end

  test "settled result can be recovered for exact revision with provider off and no new charge" do
    requests = []
    args = arguments
    adapter_discovery = @service.instance_variable_get(:@discovery)
    interrupted = ->(**_params) { raise Discovery::Conflict, "Synthetic interruption after settlement" }
    mock_provider(proposal, requests) do
      adapter_discovery.stub(:append_round!, interrupted) do
        assert_raises(Discovery::Conflict) { @service.generate!(**args) }
      end
    end
    entry = @profile.ai_spend_entries.sole
    assert_equal "settled", entry.status
    assert_equal 0, @discovery.read.fetch("revision")
    recovery = args.except(:paid_consent)
    Generation.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Recovery must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
          assert @service.recoverable?(**recovery)
          refute @service.recoverable?(**recovery.merge(locale: "ru"))
          assert_raises(Generation::Unavailable) { @service.recover!(**recovery.merge(locale: "ru")) }
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            assert_equal 1, @service.recover!(**recovery).version
          end
          refute @service.recoverable?(**recovery)
          assert_raises(Discovery::Conflict) { @service.recover!(**recovery) }
        end
      end
    end
    assert_equal 1, requests.size
    assert_equal "settled", entry.reload.status
  end

  test "adaptive transition cannot abandon recoverable v1 charge" do
    args = arguments
    requests = []
    adapter = @service.instance_variable_get(:@discovery)
    mock_provider(proposal, requests) do
      adapter.stub(:append_round!, ->(**_) { raise Discovery::Conflict, "Interrupted attachment" }) do
        assert_raises(Discovery::Conflict) { @service.generate!(**args) }
      end
    end
    transition = args.except(:paid_consent).merge(confirmation: true)
    Generation.stub(:enabled?, false) do
      assert_raises(Discovery::Conflict) { @discovery.start_adaptive!(**transition) }
      assert @service.recoverable?(**args.except(:paid_consent))
      @service.recover!(**args.except(:paid_consent))
    end
    current = @discovery.read
    row = @discovery.start_adaptive!(source_digest: current.fetch("source_digest"),
      base_revision: current.fetch("revision"), locale: "en", confirmation: true)
    assert_equal "guided_discovery_v2", row.payload.fetch("version")
    assert_equal 1, requests.size
    assert_equal "settled", @profile.ai_spend_entries.sole.status
  end

  test "capacity exhaustion blocks new paid requests before reservation or quota" do
    3.times do |batch|
      current = @discovery.read
      cards = 6.times.map do |index|
        { "text" => "Fictional work question #{batch * 6 + index}?", "options" => ["Yes", "No"], "multiple" => false, "source_ids" => [] }
      end
      @discovery.append_round!(source_digest: current.fetch("source_digest"), base_revision: current.fetch("revision"),
        locale: "en", proposal: { "questions" => cards })
      6.times do
        current = @discovery.read
        @discovery.save_answer!(source_digest: current.fetch("source_digest"), base_revision: current.fetch("revision"),
          question_id: current.dig("progress", "next_question_id"), selected: ["O-1"], note: "")
      end
    end
    assert @discovery.read.dig("progress", "capacity_exhausted")
    refute @discovery.read.dig("progress", "generation_complete")
    requests = []
    mock_provider(proposal, requests) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalDiscoveryRevision.count"] do
        refute @service.available?(**arguments.except(:paid_consent))
        assert_raises(Generation::Unavailable) { @service.generate!(**arguments) }
      end
    end
    assert_empty requests
    assert_equal "draft", @profile.reload.onboarding_state
  end

  test "a completed round can report no further gaps without profile approval" do
    requests = []
    mock_provider(proposal, requests) { @service.generate!(**arguments) }
    current = @discovery.read
    @discovery.save_answer!(source_digest: current.fetch("source_digest"),
      base_revision: current.fetch("revision"), question_id: "Q-1", selected: ["O-1"], note: "")
    mock_provider({ "questions" => [] }, requests) { @service.generate!(**arguments) }
    assert @discovery.read.dig("progress", "generation_complete")
    assert_equal "draft", @profile.reload.onboarding_state
    assert_equal 2, requests.size
  end
end
