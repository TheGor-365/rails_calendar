require "test_helper"
require_relative "../support/owner_service_catalogue_test_data"

class SavedTaskTimelineTest < ActionDispatch::IntegrationTest
  include OwnerServiceCatalogueTestData

  setup do
    @old_pilot = ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"]
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
    @owner = make_test_owner("timeline-#{SecureRandom.hex(5)}@example.test")
    @other = make_test_owner("timeline-other-#{SecureRandom.hex(5)}@example.test")
    @workspace = @owner.create_owner_workspace!
    @foreign = @other.create_owner_workspace!
    @created = Time.zone.local(2026, 12, 2, 19, 56)
    @edited = Time.zone.local(2026, 12, 3, 11, 39)
    @latest = Time.zone.local(2026, 12, 4, 9, 15)
    travel_to @created do
      InvitationDraftSession.transaction(requires_new: true) do
        @draft = make_draft(@workspace, "Synthetic timeline task")
        @creation = Activity::Recorder.record_saved_task!(workspace: @workspace, draft: @draft, action: :created)
      end
      @historical = make_draft(@workspace, "Synthetic historical task")
      @foreign_draft = make_draft(@foreign, "Synthetic foreign task")
    end
    travel_to @edited do
      @draft.with_lock do
        @draft.update!(goal: "Synthetic changed private goal")
        @edit = Activity::Recorder.record_saved_task!(workspace: @workspace, draft: @draft, action: :selection_saved)
      end
    end
  end

  teardown do
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = @old_pilot
  end

  test "exact durable creation and revision replace only matching snapshots" do
    rows = Calendar::OwnerActivity.task_items(workspace: @workspace)
    own = rows.select { |row| row[:subject_id] == @draft.id }
    assert_equal [@edit.id, @creation.id], own.map { |row| row[:event_id] }
    assert own.all? { |row| row[:projection_key].nil? }
    historical = rows.find { |row| row[:subject_id] == @historical.id }
    assert_equal "invitation-draft:#{@historical.id}:created", historical[:projection_key]
    refute rows.any? { |row| row[:subject_id] == @foreign_draft.id }
    travel_to(@latest) { @draft.update!(state: "generating") }
    own = Calendar::OwnerActivity.task_items(workspace: @workspace)
      .select { |row| row[:subject_id] == @draft.id }
    assert_equal [nil, @edit.id, @creation.id], own.map { |row| row[:event_id] }
    assert_equal "invitation_draft_updated", own.first[:status]
    assert_equal @latest, own.first[:created_at]
    assert_equal [@edit.id], Calendar::OwnerActivity.task_items(workspace: @workspace,
      from: @edited.beginning_of_day, through: @edited.beginning_of_day + 1.day).map { |row| row[:event_id] }
  end

  test "owner calendar and journal share the timeline and no task export is exposed" do
    login(@owner)
    link = owner_invitation_composer_path(draft_id: @draft.id)
    assert_no_difference(["ActivityEvent.count", "ActivityEventRead.count", "AiSpendEntry.count",
      "ClientRequestInvitation.count", "ProjectIntake.count"]) do
      get calendar_hour_path(date: "2026-12-03", hour: 11)
      assert_response :success
      assert_select "[data-hour-activity-source='invitation_draft_selection_saved'] a[href=?]", link, count: 1
      assert_select "[data-hour-activity-source='invitation_draft_updated']", count: 0
      get owner_activity_events_path(kind: "invitation_draft")
      assert_response :success
      assert_select "[data-saved-task-event-id=?] a[href=?]", @edit.id.to_s, link, count: 1
      assert_select "[data-saved-task-event-id=?] a[href=?]", @creation.id.to_s, link, count: 1
      assert_select "[data-draft-projection-key] a[href=?]", link, count: 0
      assert_select "[data-draft-projection-key=?]", "invitation-draft:#{@historical.id}:created", count: 1
      get owner_activity_events_path(kind: "invitation_draft", from: "2026-12-03", to: "2026-12-03", q: "##{@draft.id}")
      assert_response :success
      assert_select "[data-saved-task-event-id=?]", @edit.id.to_s, count: 1
      assert_select "[data-saved-task-event-id=?]", @creation.id.to_s, count: 0
      get owner_activity_events_path
      assert_response :success
      assert_select "a[href=?]", link, count: 2
      assert_select "a[href=?]", export_owner_activity_event_path(@edit), count: 0
      get export_owner_activity_event_path(@edit)
      assert_response :not_found
      ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "false"
      get owner_activity_events_path(kind: "invitation_draft")
      assert_response :success
      assert_select "a[href=?]", link, count: 0
      get calendar_hour_path(date: "2026-12-03", hour: 11)
      assert_response :success
      assert_select "a[href=?]", link, count: 0
      ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
      delete sign_out_path
      login(@other)
      get owner_activity_events_path(kind: "invitation_draft")
      assert_response :success
      assert_select "a[href=?]", link, count: 0
      get export_owner_activity_event_path(@edit)
      assert_response :not_found
    end
  end

  private

  def make_draft(workspace, title)
    workspace.invitation_draft_sessions.create!(creation_key: SecureRandom.hex(16),
      title: title, goal: "Synthetic private initial goal", locale: "en",
      selection_seed: { "version" => "selection_v2" })
  end

  def login(user)
    post account_session_path, params: { email: user.email, password: PASSWORD }
    assert_redirected_to workspace_path
  end
end
