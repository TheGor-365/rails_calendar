require "test_helper"
require "digest"
require_relative "../../support/owner_service_catalogue_test_data"

class InvitationDraftDiscoveryTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData

  setup do
    @owner = make_test_owner("discovery-owner@example.test")
    @workspace, @profile, = approved_profile_for(@owner)
    @old_key = ENV["XAI_API_KEY"]
    ENV["XAI_API_KEY"] = "xai-synthetic-test-only-no-network-key"
  end

  teardown do
    ENV["XAI_API_KEY"] = @old_key
  end

  def arguments
    { title: "Repair Rails form", goal: "Restore correct form submission", locale: "ru", paid_consent: true }
  end

  def response_for(result)
    Struct.new(:code, :body).new("200", JSON.generate(
      status: "completed", id: "resp-test-discovery",
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(result) }] }],
      usage: { input_tokens: 100, output_tokens: 80, cost_in_usd_ticks: 100_000 }
    ))
  end

  test "requires explicit authorization before spend" do
    assert_no_difference "AiSpendEntry.count" do
      assert_raises(InvitationDraft::Discovery::Unavailable) do
        InvitationDraft::Discovery.new(owner: @owner, workspace: @workspace).generate!(**arguments.merge(paid_consent: false))
      end
    end
  end

  test "provider questions are validated, cached, scoped and always allow unknown" do
    result = { "questions" => [{ "id" => "Q-1", "text" => "Что не работает?",
      "options" => ["Сохранение", "Валидация"], "multiple" => true }] }
    seen = []
    response = response_for(result)
    fake_http = Object.new
    fake_http.define_singleton_method(:request) do |request|
      seen << JSON.parse(request.body)
      response
    end
    network = ->(*_args, **_opts, &block) { block.call(fake_http) }
    service = InvitationDraft::Discovery.new(owner: @owner, workspace: @workspace)
    OwnerIntelligence::Grok.stub(:enabled?, true) do
      Net::HTTP.stub(:start, network) do
        assert_difference("AiSpendEntry.count", 1) do
          first = service.generate!(**arguments)
          assert_equal "settled", first.status
          assert_equal first.id, service.generate!(**arguments).id
          assert first.result.fetch("questions").first.fetch("allow_unknown")
          assert first.result.fetch("questions").first.fetch("allow_custom")
          assert_equal @profile.id, first.professional_profile_id
        end
      end
    end
    assert_equal 1, seen.size
    assert_equal [], seen.first.fetch("tools")
    assert_equal false, seen.first.fetch("store")
    assert_equal 1, IntakeAiQuota.sum(:call_count)
    refute_includes seen.first.fetch("input").last.fetch("content"), "Fictional test-only owner profile"
    assert_equal 0, ProjectIntake.count
  end

  test "invalid provider payload is not accepted and uncertain billing prevents retry" do
    response = response_for({ "questions" => [], "extra" => "not allowed" })
    calls = 0
    http = Object.new
    http.define_singleton_method(:request) { |_request| response }
    network = ->(*_args, **_opts, &block) { calls += 1; block.call(http) }
    service = InvitationDraft::Discovery.new(owner: @owner, workspace: @workspace)
    OwnerIntelligence::Grok.stub(:enabled?, true) do
      Net::HTTP.stub(:start, network) do
        2.times { assert_raises(InvitationDraft::Discovery::Unavailable) { service.generate!(**arguments) } }
      end
    end
    assert_equal 1, calls
    assert_equal "uncertain", @profile.ai_spend_entries.last.status
  end
end
