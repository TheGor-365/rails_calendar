require "test_helper"
require_relative "../support/owner_service_catalogue_test_data"

class SavedTaskNotificationVisibilityTest < ActionDispatch::IntegrationTest
  include OwnerServiceCatalogueTestData

  setup do
    @old_pilot = ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"]
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
    @owner = make_test_owner("task-notice-#{SecureRandom.hex(5)}@example.test")
    @other = make_test_owner("task-notice-other-#{SecureRandom.hex(5)}@example.test")
    @client = make_test_client("task-notice-client-#{SecureRandom.hex(5)}@example.test")
    @workspace = @owner.create_owner_workspace!
    @foreign = @other.create_owner_workspace!
    @draft, @event = create_saved_event(@workspace)
    @foreign_draft, @foreign_event = create_saved_event(@foreign)
    # A synthetic invalid source exercises the read boundary independently
    # of the trusted recorder.
    @bad = ActivityEvent.create!(workspace: @workspace, event_key: "foreign-source-test",
      subject_type: "InvitationDraftSession", subject_id: @foreign_draft.id,
      kind: "invitation_draft_created", title: "Synthetic invalid foreign source",
      occurred_at: Time.current)
  end

  teardown do
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = @old_pilot
  end

  test "local owner feed badges and read share one scoped policy" do
    login(@owner)
    assert_no_difference("ActivityEventRead.count") do
      get owner_notifications_path(filter: "all")
      assert_response :success
      assert_select "[data-owner-notification-id=?]", @event.id.to_s, count: 1 do
        assert_select "strong", text: "##{@draft.id} · #{@draft.display_title}"
      end
      assert_equal "##{@draft.id}", @event.reload.title
      assert_select "[data-owner-notification-id=?]", @foreign_event.id.to_s, count: 0
      assert_select "[data-owner-notification-id=?]", @bad.id.to_s, count: 0
      get workspace_badges_path(participant: @owner.id, notifications: "all"), as: :json
      assert_response :success
      payload = JSON.parse(response.body)
      assert_equal 1, payload.dig("badges", "owner_activity", "count")
      assert_includes payload.dig("notifications", "html"), %(data-owner-notification-id="#{@event.id}")
      assert_includes payload.dig("notifications", "html"), @draft.display_title
      refute_includes payload.dig("notifications", "html"), "Synthetic invalid foreign source"
    end
    assert_no_difference("ActivityEventRead.count") do
      post read_owner_notification_path(@foreign_event)
      assert_response :not_found
      post read_owner_notification_path(@bad)
      assert_response :not_found
    end
    assert_difference("ActivityEventRead.count", 1) do
      post read_owner_notification_path(@event)
      assert_redirected_to owner_invitation_composer_path(draft_id: @draft.id)
    end
    get workspace_badges_path(participant: @owner.id), as: :json
    assert_equal 0, JSON.parse(response.body).dig("badges", "owner_activity", "count")
  end

  test "saved-task revision is opt-in owner scoped and changes only for visible ledger changes" do
    login(@owner)
    get workspace_badges_path(participant: @owner.id), as: :json
    refute JSON.parse(response.body).key?("saved_tasks_revision")
    path = workspace_badges_path(participant: @owner.id, saved_tasks: "1")
    get path, as: :json
    initial = JSON.parse(response.body).fetch("saved_tasks_revision")
    assert_match(/\A[0-9a-f]{64}\z/, initial)
    get owner_artifacts_path(kind: "invitation_draft")
    assert_select "[data-wa-saved-task-surface='library'][data-wa-saved-task-revision=?]", initial
    get owner_activity_events_path(kind: "invitation_draft")
    assert_select "[data-wa-saved-task-surface='journal'][data-wa-saved-task-revision=?]", initial
    get root_path
    assert_select "[data-wa-saved-task-surface='calendar-month'][data-wa-saved-task-revision=?]", initial
    get calendar_day_path(date: Time.zone.today.iso8601)
    assert_select "[data-wa-saved-task-surface='calendar-day'][data-wa-saved-task-revision=?]", initial
    get calendar_hour_path(date: Time.zone.today.iso8601, hour: 12)
    assert_select "[data-wa-saved-task-surface='calendar-hour'][data-wa-saved-task-revision=?]", initial
    create_saved_event(@foreign)
    get path, as: :json
    assert_equal initial, JSON.parse(response.body).fetch("saved_tasks_revision")
    create_saved_event(@workspace)
    get path, as: :json
    refute_equal initial, JSON.parse(response.body).fetch("saved_tasks_revision")
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "false"
    get path, as: :json
    assert_response :not_found
    get owner_artifacts_path
    assert_select "[data-wa-saved-task-surface]", count: 0
    get root_path
    assert_select "[data-wa-saved-task-surface]", count: 0
  end

  test "pilot off denies stored event even to its owner and read all leaves it unread" do
    login(@owner)
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "false"
    get owner_notifications_path(filter: "all")
    assert_response :success
    assert_select "[data-owner-notification-id=?]", @event.id.to_s, count: 0
    assert_no_difference("ActivityEventRead.count") do
      post read_owner_notification_path(@event)
      assert_response :not_found
      post read_all_owner_notifications_path
      assert_response :redirect
    end
    get workspace_badges_path(participant: @owner.id), as: :json
    assert_response :not_found
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
    get owner_notifications_path(filter: "unread")
    assert_select "[data-owner-notification-id=?]", @event.id.to_s, count: 1
    assert_difference("ActivityEventRead.count", 1) do
      post read_all_owner_notifications_path
      assert_response :redirect
    end
  end

  test "guest client and other owner cannot access task notification" do
    get owner_notifications_path
    assert_response :not_found
    login(@client)
    get owner_notifications_path
    assert_response :not_found
    get workspace_badges_path(participant: @client.id, notifications: "all"), as: :json
    assert_response :success
    refute JSON.parse(response.body).fetch("badges").key?("owner_activity")
    delete sign_out_path
    login(@other)
    get owner_notifications_path(filter: "all")
    assert_select "[data-owner-notification-id=?]", @event.id.to_s, count: 0
    assert_select "[data-owner-notification-id=?]", @foreign_event.id.to_s, count: 1
    get workspace_badges_path(participant: @owner.id), as: :json
    assert_response :not_found
    post read_owner_notification_path(@event)
    assert_response :not_found
  end

  private

  def create_saved_event(workspace)
    InvitationDraftSession.transaction(requires_new: true) do
      draft = workspace.invitation_draft_sessions.create!(
        creation_key: SecureRandom.hex(16), title: "Synthetic notification draft",
        goal: "Synthetic private goal not in feed", locale: "en")
      [draft, Activity::Recorder.record_saved_task!(workspace: workspace, draft: draft, action: :created)]
    end
  end

  def login(user)
    post account_session_path, params: { email: user.email, password: PASSWORD }
    assert_redirected_to(user.role == "client" ? client_home_path : workspace_path)
  end
end
