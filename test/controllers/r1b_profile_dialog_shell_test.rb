require "test_helper"

class R1bProfileDialogShellTest < ActionDispatch::IntegrationTest
  setup do
    @flags = %w[RC_R1B_SCOPED_OWNER_MODE RC_LEGACY_OWNER_ADMIN_ID].to_h { |key| [key, ENV[key]] }
    ENV["RC_R1B_SCOPED_OWNER_MODE"] = "true"
    @owner = User.create!(email: "r1b-dialog-shell@example.test", role: "owner", password: "synthetic-r1b-password")
    ENV["RC_LEGACY_OWNER_ADMIN_ID"] = @owner.id.to_s
  end

  teardown do
    @flags.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] }
  end

  test "owner shell is mounted once in scoped mode and remains closed without an actual workflow" do
    post account_session_path, params: { email: @owner.email, password: "synthetic-r1b-password" }
    assert_redirected_to workspace_path
    assert_no_difference ["ProfessionalProfile.count", "AiSpendEntry.count"] do
      get workspace_path
      assert_response :success
      assert_select "body[data-controller~='wa-page-dialog']", count: 1
      assert_select "dialog.wa-page-dialog:not([open])", count: 1
      assert_select "dialog.wa-page-dialog iframe[src='about:blank'][data-wa-embedded-page]", count: 1
      assert_select "dialog.wa-page-dialog button[data-wa-page-dialog-target='backButton'][disabled]", count: 1
      assert_select "dialog.wa-confirm-dialog:not([open])", count: 1
      assert_select ".rc-mobile-dock", count: 1
      assert_select "a[data-wa-page-dialog]", count: 0
    end
    ENV.delete("RC_R1B_SCOPED_OWNER_MODE")
    get workspace_path
    assert_response :success
    assert_select "dialog.wa-page-dialog", count: 0
    assert_select "dialog.wa-confirm-dialog", count: 0
  end

  test "anonymous and client sessions do not receive the owner dialog shell" do
    get services_path
    assert_response :success
    assert_select "dialog.wa-page-dialog", count: 0
    client = User.create!(email: "r1b-dialog-client@example.test", role: "client", password: "synthetic-r1b-password",
      email_verified_at: Time.current, signup_consent_at: Time.current, signup_policy_version: "synthetic")
    post account_session_path, params: { email: client.email, password: "synthetic-r1b-password" }
    get client_home_path
    assert_response :success
    assert_select "dialog.wa-page-dialog", count: 0
  end
end
