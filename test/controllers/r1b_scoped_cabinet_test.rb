require "test_helper"

class R1bScopedCabinetTest < ActionDispatch::IntegrationTest
  setup do
    @flags = %w[RC_R1B_SCOPED_OWNER_MODE RC_LEGACY_OWNER_ADMIN_ID RC_INTAKE_PUBLIC_DEMO].to_h { |key| [key, ENV[key]] }
    ENV["RC_R1B_SCOPED_OWNER_MODE"] = "true"
    ENV.delete("RC_LEGACY_OWNER_ADMIN_ID")
    ENV["RC_INTAKE_PUBLIC_DEMO"] = "true"
    @owner = User.create!(email: "cabinet-owner@example.test", role: "owner", password: "synthetic-r1b-password")
    @other = User.create!(email: "cabinet-other@example.test", role: "owner", password: "synthetic-r1b-password")
    @other_profile = OwnerIntelligence::ManualProfile.new(owner: @other).start!
    @other_profile.update!(headline: "Foreign private cabinet marker")
    ProjectIntake.create!(title: "Unscoped private intake marker", project_type: "rails_bugfix",
      goal: "Synthetic regression fixture", demo_consent_at: Time.current)
  end

  teardown do
    @flags.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] }
  end

  test "ordinary scoped owner sees only own profile progress without implicit creation or spend" do
    post account_session_path, params: { email: @owner.email, password: "synthetic-r1b-password" }
    assert_redirected_to workspace_path
    assert_no_difference ["Workspace.count", "ProfessionalProfile.count", "AiSpendEntry.count"] do
      get workspace_path
      assert_response :success
      assert_select "#r1b-scoped-cabinet", count: 1
      assert_select "#r1b-progress", text: "0 / 6"
      assert_select ".ws-hub-tools", count: 0
      assert_select ".app-nav a[href=?]", admin_project_intakes_path, count: 0
      assert_select ".app-nav a[href=?]", consultations_path, count: 0
      assert_select ".rc-mobile-dock", count: 1
      assert_select "dialog.wa-page-dialog:not([open])", count: 1
      assert_includes response.headers.fetch("Cache-Control"), "no-store"
      assert_no_match(/Foreign private cabinet marker|Unscoped private intake marker/, response.body)
    end
    service = OwnerIntelligence::ManualProfile.new(owner: @owner)
    service.start!
    service.save_answer!(section_key: "A", selected_options: ["rails_bugfix"], notes: "", unsure: false, base_revision: 0)
    assert_no_difference ["Workspace.count", "ProfessionalProfile.count", "AiSpendEntry.count"] do
      get workspace_path, params: { profile_id: @other_profile.id }
      assert_response :success
      assert_select "#r1b-progress", text: "1 / 6"
      assert_no_match(/Foreign private cabinet marker|Unscoped private intake marker/, response.body)
    end
  end

  test "guest and client cannot read owner cabinet" do
    get workspace_path
    assert_redirected_to sign_in_path
    client = User.create!(email: "cabinet-client@example.test", role: "client", password: "synthetic-r1b-password",
      email_verified_at: Time.current, signup_consent_at: Time.current, signup_policy_version: "synthetic")
    post account_session_path, params: { email: client.email, password: "synthetic-r1b-password" }
    get workspace_path
    assert_redirected_to sign_in_path
    assert_no_match(/r1b-scoped-cabinet/, response.body)
  end
end
