require "application_system_test_case"

class R1bNativeNavigationTest < ApplicationSystemTestCase
  setup do
    @flags = %w[RC_R1B_SCOPED_OWNER_MODE RC_LEGACY_OWNER_ADMIN_ID].to_h { |key| [key, ENV[key]] }
    ENV["RC_R1B_SCOPED_OWNER_MODE"] = "true"
    ENV.delete("RC_LEGACY_OWNER_ADMIN_ID")
    @owner = User.create!(email: "native-browser@example.test", role: "owner", password: "synthetic-r1b-password")
    @service = OwnerIntelligence::ManualProfile.new(owner: @owner)
    @service.start!
    visit sign_in_path
    find("input[name=email]").set(@owner.email)
    find("input[name=password]").set("synthetic-r1b-password")
    find(".rc-account-form button[type=submit]").click
    assert_selector "#r1b-scoped-cabinet"
  end

  teardown do
    @flags&.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] }
  end

  test "direct interview departure uses existing confirmation and keeps unsaved text on cancel" do
    visit owner_setup_path(format: :html, step: "A")
    assert_selector "#r1b-question"
    fill_in "r1b-notes", with: "Review booking concurrency before estimating."
    find(".ws-owner-step[href*='step=B']").click
    assert_selector "dialog.wa-confirm-dialog[open]"
    find("dialog.wa-confirm-dialog [data-wa-page-dialog-target=keepEditing]").click
    assert_field "r1b-notes", with: "Review booking concurrency before estimating."
    find(".ws-owner-step[href*='step=B']").click
    assert_selector "dialog.wa-confirm-dialog[open]"
    find("dialog.wa-confirm-dialog [data-action='wa-page-dialog#confirmDiscard']").click
    assert_current_path owner_setup_path(format: :html, step: "B")
    assert_equal 0, @service.profile.completed_sections
  end

  test "nested interview saves and refreshes cabinet; preview edit preserves text and explicit approval refreshes profile" do
    (OwnerIntelligence::Catalog::KEYS - ["A"]).each do |key|
      @service.save_answer!(section_key: key, selected_options: key == "B" ? ["rails"] : [], notes: "", unsure: key != "B", base_revision: 0)
    end
    visit workspace_path
    find("#r1b-scoped-cabinet a[data-wa-page-dialog][href*='/workspace/setup']").click
    assert_selector "dialog.wa-page-dialog[open]"
    within_frame(find("iframe.wa-page-dialog__page")) do
      assert_selector "#r1b-question"
      find("#r1b-choice-rails_bugfix").check
      find(".ws-owner-form button[type=submit]").click
      assert_selector "[role=progressbar][aria-valuenow='6']"
      find("a[href*='/workspace/setup/review']").click
      assert_selector "#r1b-headline"
      fill_in "r1b-headline", with: "Rails booking maintenance"
      fill_in "r1b-private_summary", with: "Review concurrent booking writes and PostgreSQL constraints before quoting."
      fill_in "r1b-public_summary", with: "Rails maintenance and testing."
      find(".ws-owner-form button[type=submit]").click
      assert_selector "#r1b-exact-profile"
      find("button[name=edit_preview]").click
      assert_field "r1b-headline", with: "Rails booking maintenance"
      assert_field "r1b-private_summary", with: "Review concurrent booking writes and PostgreSQL constraints before quoting."
      find(".ws-owner-form button[type=submit]").click
      assert_selector "#r1b-exact-profile"
      find("button[name=confirmation]").click
      assert_no_selector "button[name=confirmation]"
      assert_selector "#r1b-exact-profile", text: "Rails booking maintenance"
    end
    assert_selector "#r1b-cabinet-context", text: "Rails booking maintenance", visible: :all
    assert_equal "approved", @service.profile.onboarding_state
    assert_equal 1, @service.profile.professional_context_snapshots.count
  end
end
