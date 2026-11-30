require "test_helper"
require_relative "../support/owner_service_catalogue_test_data"

class OwnerInvitationDraftsTest < ActionDispatch::IntegrationTest
  include OwnerServiceCatalogueTestData

  setup do
    @previous_pilot = ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"]
    @previous_key = ENV["XAI_API_KEY"]
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
    ENV["XAI_API_KEY"] = "xai-synthetic-test-only-no-network-key"
    @owner = make_test_owner("draft-session-owner@example.test")
    @other = make_test_owner("draft-session-other@example.test")
    @client = make_test_client("draft-session-client@example.test")
    @workspace, @profile, = approved_profile_for(@owner)
    approved_profile_for(@other)
  end

  teardown do
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = @previous_pilot
    ENV["XAI_API_KEY"] = @previous_key
  end

  test "draft creation is idempotent and private, GET never spends" do
    login(@owner)
    assert_no_difference ["AiSpendEntry.count", "ClientRequestInvitation.count", "ProjectIntake.count"] do
      assert_difference("InvitationDraftSession.count", 1) do
        post owner_invitation_drafts_path, params: attributes, as: :json
        assert_response :created
        @id = data.fetch("id")
        post owner_invitation_drafts_path, params: attributes, as: :json
        assert_response :created
        assert_equal @id, data.fetch("id")
        post owner_invitation_drafts_path, params: attributes.merge(title: "Different task"), as: :json
        assert_response :conflict
      end
      get owner_invitation_draft_path(@id)
      assert_response :success
      assert_equal "draft", data.fetch("state")
      assert_equal "no-store", response.headers["Cache-Control"]
      get owner_invitation_drafts_path
      assert_response :success
      assert_equal [@id], data.map { |row| row.fetch("id") }
      delete sign_out_path
      login(@other)
      get owner_invitation_draft_path(@id)
      assert_response :not_found
      patch answer_owner_invitation_draft_path(@id), params: {}, as: :json
      assert_response :not_found
      post discover_owner_invitation_draft_path(@id), params: { paid_consent: true, revision: 0 }, as: :json
      assert_response :not_found
      get owner_invitation_drafts_path
      assert_empty data
      delete sign_out_path
      login(@client)
      get owner_invitation_draft_path(@id)
      assert_response :unauthorized
      delete sign_out_path
      get owner_invitation_draft_path(@id)
      assert_response :unauthorized
    end
  end

  test "explicit discovery persists question cards, duplicate start is free, autosave rejects stale and invalid answers" do
    login(@owner)
    post owner_invitation_drafts_path, params: attributes, as: :json
    id, revision = data.values_at("id", "revision")
    assert_no_difference "AiSpendEntry.count" do
      post discover_owner_invitation_draft_path(id), params: { paid_consent: false, revision: revision }, as: :json
      assert_response :unprocessable_entity
    end
    calls = 0
    result = { questions: [{ id: "Q-1", text: "What fails?", options: ["Save", "Validate"], multiple: false }] }
    fake = Struct.new(:code, :body).new("200", JSON.generate(
      status: "completed", id: "test-session-discovery",
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(result) }] }],
      usage: { input_tokens: 100, output_tokens: 80, cost_in_usd_ticks: 100_000 }
    ))
    http = Object.new
    http.define_singleton_method(:request) { |_request| fake }
    network = ->(*_args, **_kwargs, &block) { calls += 1; block.call(http) }
    OwnerIntelligence::Grok.stub(:enabled?, true) do
      Net::HTTP.stub(:start, network) do
        assert_difference("AiSpendEntry.count", 1) do
          2.times do
            post discover_owner_invitation_draft_path(id), params: { paid_consent: true, revision: revision }, as: :json
            assert_response :success
            assert_equal "questions", data.fetch("state")
          end
        end
      end
    end
    assert_equal 1, calls
    get owner_invitation_draft_path(id)
    revision = data.fetch("revision")
    assert data.fetch("questions").first.fetch("allow_unknown")
    assert data.fetch("questions").first.fetch("allow_custom")
    answer = { selected: [], custom: "", unknown: true }
    patch answer_owner_invitation_draft_path(id), params: {
      revision: revision, question_id: "Q-1", answer: answer.merge(selected: ["Save"])
    }, as: :json
    assert_response :unprocessable_entity
    patch answer_owner_invitation_draft_path(id), params: {
      revision: revision, question_id: "Q-1", answer: answer
    }, as: :json
    assert_response :success
    assert_equal "ready", data.fetch("state")
    assert data.fetch("answers").fetch("Q-1").fetch("unknown")
    patch answer_owner_invitation_draft_path(id), params: {
      revision: revision, question_id: "Q-1", answer: { selected: ["Save"], custom: "", unknown: false }
    }, as: :json
    assert_response :conflict
    get owner_invitation_draft_path(id)
    assert data.fetch("answers").fetch("Q-1").fetch("unknown")
    patch answer_owner_invitation_draft_path(id), params: {
      revision: data.fetch("revision"), question_id: "Q-1", answer: { selected: [], custom: "Needs client clarification", unknown: false }
    }, as: :json
    assert_response :success
    assert_equal "Needs client clarification", data.fetch("answers").fetch("Q-1").fetch("custom")
    assert_equal 1, AiSpendEntry.count
    assert_equal 0, ClientRequestInvitation.count
  end

  test "unavailable provider preserves task and does not automatically retry" do
    login(@owner)
    post owner_invitation_drafts_path, params: attributes, as: :json
    id, revision = data.values_at("id", "revision")
    OwnerIntelligence::Grok.stub(:enabled?, false) do
      assert_no_difference "AiSpendEntry.count" do
        post discover_owner_invitation_draft_path(id), params: { paid_consent: true, revision: revision }, as: :json
        assert_response :service_unavailable
        assert_equal "failed", data.fetch("state")
        post discover_owner_invitation_draft_path(id), params: { paid_consent: true, revision: revision }, as: :json
        assert_response :success
        assert_equal "failed", data.fetch("state")
      end
    end
    get owner_invitation_draft_path(id)
    assert_equal attributes.fetch(:goal), data.fetch("goal")
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "false"
    get owner_invitation_draft_path(id)
    assert_response :not_found
  end

  private

  def attributes
    { creation_key: "a" * 32, title: "Repair Rails form", goal: "Restore correct form submission", locale: "ru" }
  end

  def data
    JSON.parse(response.body)
  end

  def login(user)
    post account_session_path, params: { email: user.email, password: PASSWORD }
    assert_redirected_to(user.role == "client" ? client_home_path : workspace_path)
  end
end
