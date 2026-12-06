require "test_helper"

class R1bOwnerSetupControllerTest < ActionDispatch::IntegrationTest
  setup do
    @owner = User.create!(email: "r1b-http-owner@example.test", role: "owner", password: "synthetic-r1b-password")
    @other = User.create!(email: "r1b-http-other@example.test", role: "owner", password: "synthetic-r1b-password")
    @client = User.create!(email: "r1b-http-client@example.test", role: "client", password: "synthetic-r1b-password",
      email_verified_at: Time.current, signup_consent_at: Time.current, signup_policy_version: "synthetic")
  end

  test "guest and verified client cannot read or mutate private profile" do
    assert_no_difference ["ProfessionalProfile.count", "OwnerInterviewAnswer.count", "AiSpendEntry.count"] do
      get owner_setup_path
      assert_response :unauthorized
      post start_owner_setup_path
      assert_response :unauthorized
      sign_in(@client)
      get owner_setup_path
      assert_response :unauthorized
      post start_owner_setup_path
      assert_response :unauthorized
      patch owner_setup_section_path(section_key: "B"), params: { owner_answer: { base_revision: 0, unsure: true } }, as: :json
      assert_response :unauthorized
    end
  end

  test "commands bind to authenticated owner not caller supplied identifiers and approval is explicit" do
    foreign = OwnerIntelligence::ManualProfile.new(owner: @other).start!
    sign_in(@owner)
    assert_no_difference "ProfessionalProfile.count" do
      get owner_setup_path, params: { profile_id: foreign.id }
      assert_response :success
      assert_equal "not_started", response.parsed_body.fetch("state")
      assert_includes response.headers["Cache-Control"], "no-store"
    end
    post start_owner_setup_path, params: { profile_id: foreign.id }, as: :json
    assert_response :success
    profile = @owner.reload.owner_workspace.professional_profile
    refute_equal foreign.id, profile.id
    OwnerIntelligence::Catalog::KEYS.each do |key|
      patch owner_setup_section_path(section_key: key), params: { profile_id: foreign.id, owner_answer: {
        base_revision: 0, selected_options: key == "B" ? ["rails"] : [], notes: "", unsure: key != "B"
      } }, as: :json
      assert_response :success
    end
    assert_equal 0, foreign.owner_interview_answers.count
    assert_equal 6, profile.completed_sections
    patch owner_setup_section_path(section_key: "B"), params: { owner_answer: {
      base_revision: 0, selected_options: ["ruby"], notes: "", unsure: false } }, as: :json
    assert_response :conflict
    summary = { headline: "Rails repair", private_summary: "Synthetic private review", public_summary: "Draft only" }
    review = nil
    assert_no_difference ["ProfessionalContextSnapshot.count", "AiSpendEntry.count"] do
      post owner_setup_review_path, params: { professional_profile: summary }, as: :json
      assert_response :success
      review = response.parsed_body.fetch("review_token")
      post owner_setup_approve_path, params: { professional_profile: summary, review_token: review }, as: :json
      assert_response :unprocessable_entity
      post owner_setup_approve_path, params: { professional_profile: summary, review_token: "0" * 64, confirmation: true }, as: :json
      assert_response :conflict
    end
    assert_difference "ProfessionalContextSnapshot.count", 1 do
      post owner_setup_approve_path, params: { professional_profile: summary, review_token: review, confirmation: true }, as: :json
      assert_response :success
    end
    assert_nil foreign.reload.approved_snapshot
    assert_equal "approved", profile.reload.onboarding_state
    assert_equal ["private"], profile.professional_capabilities.pluck(:privacy_scope)
    delete sign_out_path
    get owner_setup_path
    assert_response :unauthorized
  end

  private

  def sign_in(user)
    post account_session_path, params: { email: user.email, password: "synthetic-r1b-password" }
    assert_response :redirect
  end
end
