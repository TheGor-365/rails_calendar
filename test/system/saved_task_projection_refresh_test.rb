require "application_system_test_case"
require_relative "../support/owner_service_catalogue_test_data"

class SavedTaskProjectionRefreshTest < ApplicationSystemTestCase
  include OwnerServiceCatalogueTestData

  setup do
    @old_pilot = ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"]
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
    @owner = make_test_owner("saved-task-refresh@example.test")
    @workspace = @owner.create_owner_workspace!
    visit sign_in_path
    fill_in "Email address", with: @owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path
  end

  teardown do
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = @old_pilot
  end

  test "library and journal refresh authorized results without replacing filters" do
    first = create_task("Synthetic refresh first")
    visit owner_artifacts_path(kind: "invitation_draft", q: "Synthetic refresh")
    assert_selector "[data-invitation-draft-id='#{first.id}']"
    field = find("#wa-library-search")
    field.click
    page.execute_script("window.__savedFilter = document.querySelector('#wa-library-search')")
    second = create_task("Synthetic refresh second")
    page.execute_script("window.dispatchEvent(new Event('wa:saved-task-committed'))")
    assert_selector "[data-invitation-draft-id='#{second.id}']", wait: 10
    assert_selector "[data-wa-library-target='count']", text: "2", exact_text: true
    assert_equal "Synthetic refresh", field.value
    assert page.evaluate_script("document.activeElement === window.__savedFilter && document.querySelector('#wa-library-search') === window.__savedFilter")

    visit owner_activity_events_path(kind: "invitation_draft", q: "Synthetic refresh")
    assert_selector "#activity-results [data-saved-task-event-id]", count: 2
    page.execute_script("window.__savedJournalFilter = document.querySelector('.wa-activity-journal__filters input[name=q]')")
    third = create_task("Synthetic refresh third")
    page.execute_script("document.activeElement.blur(); window.dispatchEvent(new Event('wa:saved-task-committed'))")
    assert_selector "#activity-results a[href='#{owner_invitation_composer_path(draft_id: third.id)}']", wait: 10
    assert_selector "#activity-results [data-saved-task-event-id]", count: 3
    assert page.evaluate_script("document.querySelector('.wa-activity-journal__filters input[name=q]') === window.__savedJournalFilter")
    assert_equal "Synthetic refresh", find(".wa-activity-journal__filters input[name=q]").value
  end

  private

  def create_task(title)
    InvitationDraftSession.transaction(requires_new: true) do
      draft = @workspace.invitation_draft_sessions.create!(creation_key: SecureRandom.hex(16),
        title: title, goal: "Synthetic private task", locale: "en")
      Activity::Recorder.record_saved_task!(workspace: @workspace, draft: draft, action: :created)
      draft
    end
  end
end
