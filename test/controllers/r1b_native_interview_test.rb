require "test_helper"

class R1bNativeInterviewTest < ActionDispatch::IntegrationTest
  setup do
    @old = ENV["RC_R1B_SCOPED_OWNER_MODE"]
    ENV["RC_R1B_SCOPED_OWNER_MODE"] = "true"
    @owner = User.create!(email: "native-interview@example.test", role: "owner", password: "synthetic-r1b-password")
  end

  teardown do
    @old.nil? ? ENV.delete("RC_R1B_SCOPED_OWNER_MODE") : ENV["RC_R1B_SCOPED_OWNER_MODE"] = @old
  end

  test "native private interview starts explicitly and resumes saved canonical revisions" do
    get owner_setup_path(format: :html)
    assert_response :unauthorized
    post account_session_path, params: { email: @owner.email, password: "synthetic-r1b-password" }
    assert_no_difference ["ProfessionalProfile.count", "AiSpendEntry.count"] do
      get owner_setup_path(format: :html)
      assert_response :success
      assert_select "#r1b-interview"
      assert_select "form[action=?]", start_owner_setup_path(format: :html)
    end
    assert_difference "ProfessionalProfile.count", 1 do
      post start_owner_setup_path(format: :html)
      assert_response :see_other
    end
    follow_redirect!
    assert_select "#r1b-question", count: 1
    assert_select "[role=progressbar][aria-valuenow='0']"
    assert_difference "OwnerInterviewAnswerRevision.count", 1 do
      patch owner_setup_section_path(format: :html, section_key: "A"), params: {
        owner_answer: { base_revision: "0", selected_options: ["rails_bugfix"], notes: "Synthetic scope", unsure: "0" }
      }
      assert_response :see_other
    end
    follow_redirect!
    assert_select "[role=progressbar][aria-valuenow='1']"
    get owner_setup_path(format: :html, step: "A")
    assert_select "input[value=rails_bugfix][checked]"
    assert_select "textarea#r1b-notes", text: "Synthetic scope"
    assert_no_difference "OwnerInterviewAnswerRevision.count" do
      patch owner_setup_section_path(format: :html, section_key: "A"), params: {
        owner_answer: { base_revision: "0", selected_options: ["rails_api"], notes: "Unsaved edit", unsure: "0" }
      }
      assert_response :conflict
      assert_select "textarea#r1b-notes", text: "Unsaved edit"
      assert_select ".ws-owner-form button[disabled]"
    end
    get owner_setup_path(format: :html, step: "A")
    assert_select "input[value=rails_bugfix][checked]"
  end
end
