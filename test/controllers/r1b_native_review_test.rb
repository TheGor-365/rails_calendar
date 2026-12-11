require "test_helper"

class R1bNativeReviewTest < ActionDispatch::IntegrationTest
  setup do
    @old = ENV["RC_R1B_SCOPED_OWNER_MODE"]
    ENV["RC_R1B_SCOPED_OWNER_MODE"] = "true"
    @owner = User.create!(email: "native-review@example.test", role: "owner", password: "synthetic-r1b-password")
    @service = OwnerIntelligence::ManualProfile.new(owner: @owner)
    @text = { headline: "Rails maintenance", private_summary: "Private synthetic profile summary.", public_summary: "Private draft." }
  end

  teardown do
    @old.nil? ? ENV.delete("RC_R1B_SCOPED_OWNER_MODE") : ENV["RC_R1B_SCOPED_OWNER_MODE"] = @old
  end

  test "native review is private, exact, explicit and revision bound" do
    get owner_setup_review_page_path
    assert_response :unauthorized
    post account_session_path, params: { email: @owner.email, password: "synthetic-r1b-password" }
    @service.start!
    get owner_setup_review_page_path
    assert_redirected_to owner_setup_path(format: :html)
    OwnerIntelligence::Catalog::KEYS.each do |key|
      @service.save_answer!(section_key: key, selected_options: key == "B" ? ["rails"] : [], notes: "", unsure: key != "B", base_revision: 0)
    end
    get owner_setup_review_page_path
    assert_response :success
    assert_select "#r1b-profile-review", count: 1
    assert_no_difference ["ProfessionalContextSnapshot.count", "AiSpendEntry.count"] do
      post owner_setup_review_path(format: :html), params: { professional_profile: @text }
      assert_response :success
      assert_select "#r1b-exact-profile", count: 1
      assert_select ".ws-owner-skill-chip", text: "Ruby on Rails"
      assert_select "input[name=review_token]", count: 1
      @token = css_select("input[name=review_token]").first["value"]
      post owner_setup_approve_path(format: :html), params: { professional_profile: @text, review_token: @token }
      assert_response :unprocessable_entity
      @service.save_answer!(section_key: "B", selected_options: ["ruby"], notes: "", unsure: false, base_revision: 1)
      post owner_setup_approve_path(format: :html), params: { professional_profile: @text, review_token: @token, confirmation: "1" }
      assert_response :conflict
      assert_select "input#r1b-headline[value=?]", @text[:headline]
      assert_select "input[name=review_token]", count: 0
    end
    post owner_setup_review_path(format: :html), params: { professional_profile: @text }
    @token = css_select("input[name=review_token]").first["value"]
    assert_difference "ProfessionalContextSnapshot.count", 1 do
      post owner_setup_approve_path(format: :html), params: { professional_profile: @text, review_token: @token, confirmation: "1" }
      assert_response :see_other
    end
    follow_redirect!
    assert_response :success
    assert_select "#r1b-exact-profile", count: 1
    assert_select "input[name=review_token]", count: 0
    assert_equal "approved", @service.profile.onboarding_state
    assert_equal ["private"], @service.profile.professional_capabilities.pluck(:privacy_scope)
  end
end
