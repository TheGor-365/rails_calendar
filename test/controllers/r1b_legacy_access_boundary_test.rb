require "test_helper"

class R1bLegacyAccessBoundaryTest < ActionDispatch::IntegrationTest
  FLAGS = %w[RC_R1B_SCOPED_OWNER_MODE RC_LEGACY_OWNER_ADMIN_ID RAILS_CALENDAR_PUBLIC_DEMO_MODE RC_INTAKE_PUBLIC_DEMO].freeze

  setup do
    @previous_flags = FLAGS.to_h { |key| [key, ENV[key]] }
    ENV["RC_R1B_SCOPED_OWNER_MODE"] = "true"
    ENV.delete("RC_LEGACY_OWNER_ADMIN_ID")
    # Even an accidentally retained demo flag cannot expose legacy rows in scoped mode.
    ENV["RAILS_CALENDAR_PUBLIC_DEMO_MODE"] = "true"
    ENV["RC_INTAKE_PUBLIC_DEMO"] = "true"
    @owner = User.create!(email: "r1b-legacy-allowed@example.test", role: "owner", password: "synthetic-r1b-password")
    @other = User.create!(email: "r1b-legacy-denied@example.test", role: "owner", password: "synthetic-r1b-password")
    @consultation = consultations(:one)
    @intake = ProjectIntake.create!(title: "Private legacy booking issue", project_type: "rails_bugfix",
      goal: "Investigate a synthetic issue in a booking application", demo_consent_at: Time.current)
  end

  teardown do
    @previous_flags.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] }
  end

  test "scoped owner can use own profile but cannot read or mutate global legacy modules" do
    ENV["RC_LEGACY_OWNER_ADMIN_ID"] = @owner.id.to_s
    sign_in(@other)
    get owner_setup_path
    assert_response :success
    assert_equal "not_started", response.parsed_body.fetch("state")
    post start_owner_setup_path
    assert_response :success
    get workspace_path
    assert_response :success
    assert_select "#r1b-scoped-cabinet", count: 1
    assert_select ".ws-hub-tools", count: 0
    get root_path
    assert_redirected_to admin_login_path
    get calendar_day_path(date: @consultation.start_time.to_date.iso8601)
    assert_redirected_to admin_login_path
    get calendar_hour_path(date: @consultation.start_time.to_date.iso8601, hour: 10)
    assert_redirected_to admin_login_path
    get consultations_path
    assert_redirected_to admin_login_path
    get consultation_path(@consultation)
    assert_redirected_to admin_login_path
    get new_consultation_path
    assert_redirected_to admin_login_path
    get edit_consultation_path(@consultation)
    assert_redirected_to admin_login_path
    title = @consultation.title
    patch consultation_path(@consultation), params: { consultation: { title: "Unauthorized" } }
    assert_redirected_to admin_login_path
    assert_equal title, @consultation.reload.title
    assert_no_difference "Consultation.count" do
      delete consultation_path(@consultation)
      assert_redirected_to admin_login_path
    end
    get admin_project_intakes_path
    assert_redirected_to admin_login_path
    get new_project_intake_path
    assert_redirected_to admin_login_path
    get project_intake_path(@intake)
    assert_response :not_found
    assert_no_difference ["IntakeMessage.count", "AiSpendEntry.count"] do
      post reply_project_intake_path(@intake), params: { answer: "Unauthorized" }
      assert_response :not_found
      post draft_spec_admin_project_intake_path(@intake)
      assert_redirected_to admin_login_path
    end
    get project_intake_quiz_path(@intake)
    assert_response :forbidden
    assert_no_difference "IntakeAnswer.count" do
      patch project_intake_quiz_answer_path(@intake, question_key: "unknown"), params: { quiz: { unsure: "1" } }
      assert_response :forbidden
    end
  end

  test "legacy owner access requires explicit canonical id; credential administrator remains separate" do
    sign_in(@owner)
    get workspace_path
    assert_response :success
    assert_select "#r1b-scoped-cabinet", count: 1
    assert_select ".ws-hub-tools", count: 0
    ENV["RC_LEGACY_OWNER_ADMIN_ID"] = "0"
    get consultations_path
    assert_redirected_to admin_login_path
    ENV["RC_LEGACY_OWNER_ADMIN_ID"] = @owner.id.to_s
    get workspace_path
    assert_response :success
    get consultation_path(@consultation)
    assert_response :success
    get admin_project_intakes_path
    assert_response :success
    delete sign_out_path
    get consultations_path
    assert_redirected_to admin_login_path
    ENV.delete("RC_LEGACY_OWNER_ADMIN_ID")
    post admin_session_path, params: { username: ENV.fetch("RAILS_CALENDAR_ADMIN_USERNAME"), password: ENV.fetch("RAILS_CALENDAR_ADMIN_PASSWORD") }
    assert_redirected_to consultations_path
    get consultation_path(@consultation)
    assert_response :success
    get owner_setup_path
    assert_response :unauthorized
  end

  private

  def sign_in(user)
    post account_session_path, params: { email: user.email, password: "synthetic-r1b-password" }
    assert_redirected_to workspace_path
  end
end
