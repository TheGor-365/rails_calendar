require "test_helper"
require_relative "../support/owner_service_catalogue_test_data"
require "uri"

class E2ClientInvitationTest < ActionDispatch::IntegrationTest
  include OwnerServiceCatalogueTestData

  setup do
    @prior_pilot = ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"]
    @prior_ai = ENV["RC_GROK_ENABLED"]
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
    ENV["RC_GROK_ENABLED"] = "false"
    @owner = make_test_owner("e2-own-#{SecureRandom.hex(5)}@example.test")
    @owner_b = make_test_owner("e2-other-#{SecureRandom.hex(5)}@example.test")
    @client = make_test_client("e2-client-#{SecureRandom.hex(5)}@example.test")
    @client_b = make_test_client("e2-other-client-#{SecureRandom.hex(5)}@example.test")
    @workspace, _, _, caps = approved_profile_for(@owner)
    @workspace_b, _, _, = approved_profile_for(@owner_b)
    @offering = published_service(@workspace, caps.first)
    @seed = "Owner's unverified confidential synthetic requirements for a Rails form."
  end

  teardown do
    @prior_pilot.nil? ? ENV.delete("RC_LOCAL_CLIENT_REQUESTS_ENABLED") : ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = @prior_pilot
    @prior_ai.nil? ? ENV.delete("RC_GROK_ENABLED") : ENV["RC_GROK_ENABLED"] = @prior_ai
  end

  test "month to day to hour surfaces the same owner AI activity and source without cross-workspace leak" do
    conversation = @workspace.owner_ai_conversations.create!(
      title: "Fictional calendar AI source", scope: "owner_general", state: "active"
    )
    occurred = conversation.created_at.in_time_zone
    date = occurred.to_date.iso8601
    source = owner_ai_conversation_path(conversation)

    login(@owner)
    assert_no_difference ["AiSpendEntry.count", "ActivityEvent.count"] do
      get root_path(start_date: date)
      assert_response :success
      assert_select "a.calendar-event-link[href=?]", source, minimum: 1

      get calendar_day_path(date: date)
      assert_response :success
      assert_select "[data-calendar-day-total]", minimum: 1
      assert_select "li[data-calendar-activity-hour=?]", occurred.hour.to_s do
        assert_select "a[href=?]", source, minimum: 1
      end
      assert_select "details[data-calendar-hour=?]", occurred.hour.to_s, minimum: 1

      get calendar_hour_path(date: date, hour: occurred.hour)
      assert_response :success
      assert_select "[data-calendar-hour-total]", minimum: 1
      assert_select "li[data-hour-activity-source='conversation_created']" do
        assert_select "a[href=?]", source, minimum: 1
      end
    end

    sign_out
    login(@owner_b)
    get calendar_day_path(date: date)
    assert_response :success
    assert_select "li[data-calendar-activity-hour=?]", occurred.hour.to_s, text: /Fictional calendar AI source/, count: 0
    assert_select "a[href=?]", source, count: 0
    get calendar_hour_path(date: date, hour: occurred.hour)
    assert_response :success
    assert_select "a[href=?]", source, count: 0
  end

  test "artifact library indexes owner conversations and service revisions without leaking another workspace" do
    conversation = @workspace.owner_ai_conversations.create!(
      title: "Client proposal discovery", scope: "owner_general", state: "active"
    )
    conversation.owner_ai_messages.create!(
      role: "owner", state: "draft", sequence: 1, body: "Discuss API reliability and delivery"
    )
    version = @offering.latest_version

    login(@owner)
    get owner_artifacts_path(kind: "conversation", q: "Client proposal discovery")
    assert_response :success
    assert_select "[data-kind='conversation'][data-wa-library-target='item']", minimum: 1
    assert_select "a[href=?]", owner_ai_conversation_path(conversation), minimum: 1

    get export_owner_artifact_path(kind: "conversation", id: conversation.id)
    assert_response :success
    assert_equal "text/plain", response.media_type
    payload = JSON.parse(response.body)
    assert_equal "conversation", payload.fetch("type")
    assert_equal "Discuss API reliability and delivery", payload.fetch("content").first.fetch("body")
    assert_equal @owner.email, payload.fetch("author")

    get owner_artifacts_path(kind: "service", q: version.title)
    assert_response :success
    assert_select "[data-kind='service'][data-wa-library-target='item']", minimum: 1
    assert_select "a[href=?]", owner_service_path(@offering), minimum: 1

    get export_owner_artifact_path(kind: "service", id: version.id)
    assert_response :success
    service_payload = JSON.parse(response.body)
    assert_equal "service", service_payload.fetch("type")
    assert_equal version.id, service_payload.fetch("id")
    assert_equal version.canonical_data.fetch("summary"), service_payload.fetch("content").fetch("summary")

    sign_out
    login(@owner_b)
    get owner_artifacts_path(kind: "conversation", q: "Client proposal discovery")
    assert_response :success
    assert_select "[data-kind='conversation'][data-wa-library-target='item']", count: 0
    get export_owner_artifact_path(kind: "conversation", id: conversation.id)
    assert_response :not_found

    get owner_artifacts_path(kind: "service", q: version.title)
    assert_response :success
    assert_select "[data-kind='service'][data-wa-library-target='item']", count: 0
    get export_owner_artifact_path(kind: "service", id: version.id)
    assert_response :not_found
  end

  test "artifact library indexes persisted AI result and exports private provenance" do
    entry = AiSpendEntry.create!(
      professional_profile: @workspace.professional_profile,
      operation: OwnerAi::Composer::VERSION, model: "local-test-model",
      request_digest: Digest::SHA256.hexdigest(SecureRandom.hex(16)),
      status: "settled", reserved_ticks: 0, charged_ticks: 0,
      result: {
        "purpose" => "intake_questions",
        "heading" => "Rails contact form review",
        "draft" => "Check server validation and acceptance requirements",
        "questions" => [], "cautions" => [], "next_step" => "Review"
      }
    )

    login(@owner)
    get owner_artifacts_path(kind: "ai", q: "Rails contact form review")
    assert_response :success
    assert_select "h1", text: "Library"
    assert_select "[data-controller='wa-library']", count: 1
    assert_select "[data-wa-library-target='search']", count: 1
    assert_select "[data-wa-library-target='kind']", count: 1
    assert_select "[data-wa-library-target='from']", count: 1
    assert_select "[data-wa-library-target='to']", count: 1
    assert_select "[data-wa-library-target='chip'][data-kind='ai']", count: 1
    assert_select "[data-controller='wa-accordion']", minimum: 1
    assert_select "a[aria-current='page'][href=?]", owner_artifacts_path, minimum: 1
    assert_select "a[href=?]", export_owner_artifact_path(kind: "ai", id: entry.id), minimum: 1
    get export_owner_artifact_path(kind: "ai", id: entry.id)
    assert_response :success
    assert_equal "text/plain", response.media_type
    payload = JSON.parse(response.body)
    assert_equal "ai", payload.fetch("type")
    assert_equal entry.id, payload.fetch("id")
    assert_equal "local-test-model", payload.fetch("source")
    assert_equal "Rails contact form review", payload.fetch("content").fetch("heading")

    sign_out
    login(@owner_b)
    get owner_artifacts_path(kind: "ai", q: "Rails contact form review")
    assert_response :success
    assert_select "body", text: /Rails contact form review/, count: 0
    get export_owner_artifact_path(kind: "ai", id: entry.id)
    assert_response :not_found
  end

  test "owner calendar and day show persisted invitation only within its workspace" do
    login(@owner)
    issue_invitation
    invitation = @workspace.client_request_invitations.order(:id).last
    assert invitation
    day = invitation.created_at.in_time_zone.to_date

    get root_path(start_date: day.iso8601)
    assert_response :success
    assert_select "details.wa-calendar-activity[data-controller='wa-accordion']", count: 1
    assert_select ".wa-calendar-activity__item[href=?]", owner_invitation_path(invitation), minimum: 1
    assert_select "button[data-action='click->wa-calendar-create#open']", minimum: 1
    assert_select "form[data-action='submit->wa-calendar-create#save']", minimum: 1

    get calendar_day_path(date: day.iso8601)
    assert_response :success
    assert_select "details.wa-calendar-activity[data-controller='wa-accordion']", count: 1
    assert_select ".wa-calendar-activity__item[href=?]", owner_invitation_path(invitation), minimum: 1
    # Hour disclosures now use native details with a floating panel, not
    # the height-animating accordion used by the separate history section.
    hour = invitation.created_at.in_time_zone.hour
    selector = "details.wa-calendar-hour-activity[data-calendar-hour='#{hour}']"
    assert_select selector, count: 1 do
      assert_select "> summary", count: 1
      assert_select "> .wa-calendar-hour-activity__body a[href=?]", owner_invitation_path(invitation), minimum: 1
    end
    if hour >= 12
      assert_select "#{selector}.wa-calendar-hour-activity--opens-up", count: 1
    else
      assert_select "#{selector}.wa-calendar-hour-activity--opens-up", count: 0
    end
    assert_select ".wa-calendar-hour-activity__entry[href=?]", owner_invitation_path(invitation), minimum: 1
    assert_select ".wa-calendar-hour-activity[style*='top: #{invitation.created_at.in_time_zone.hour * Calendar::DayEventLayout::HOUR_HEIGHT_PX + 3}px']", minimum: 1

    sign_out
    login(@owner_b)
    get root_path(start_date: day.iso8601)
    assert_response :success
    assert_select ".wa-calendar-activity__item[href=?]", owner_invitation_path(invitation), count: 0
    get calendar_day_path(date: day.iso8601)
    assert_response :success
    assert_select ".wa-calendar-hour-activity__entry[href=?]", owner_invitation_path(invitation), count: 0
  end

  test "notification inbox is owner-scoped, persists read receipts and links to source" do
    login(@owner)
    issue_invitation
    invite = @workspace.client_request_invitations.order(:id).last
    event = @workspace.activity_events.find_by!(
      subject_type: "ClientRequestInvitation", subject_id: invite.id, kind: "invitation_issued"
    )

    assert_equal 1, Activity::Inbox.unread_for(owner: @owner)
      .where(id: event.id).count
    get owner_notifications_path
    assert_response :success
    assert_select "h1", text: "Notifications"
    assert_select "form[action=?]", read_owner_notification_path(event), minimum: 1

    assert_no_difference("ActivityEventRead.count") do
      get owner_notifications_path
      assert_response :success
    end

    assert_difference("ActivityEventRead.count", 1) do
      post read_owner_notification_path(event)
      assert_redirected_to owner_invitation_path(invite)
    end
    assert_equal 0, Activity::Inbox.unread_for(owner: @owner)
      .where(id: event.id).count
    assert_no_difference("ActivityEventRead.count") do
      post read_owner_notification_path(event)
      assert_redirected_to owner_invitation_path(invite)
    end

    get owner_notifications_path(filter: "all")
    assert_response :success
    assert_select "a[href=?]", owner_invitation_path(invite), minimum: 1

    sign_out
    login(@owner_b)
    get owner_notifications_path(filter: "all")
    assert_response :success
    assert_select "a[href=?]", owner_invitation_path(invite), count: 0
    post read_owner_notification_path(event)
    assert_response :not_found
    assert_equal 0, ActivityEventRead.where(owner_user_id: @owner_b.id,
      activity_event_id: event.id).count
  end

  test "mark all notifications records bounded idempotent receipts per owner" do
    login(@owner)
    issue_invitation
    first = @workspace.client_request_invitations.order(:id).last
    event = @workspace.activity_events.find_by!(
      subject_type: "ClientRequestInvitation", subject_id: first.id, kind: "invitation_issued"
    )
    assert Activity::Inbox.unread_for(owner: @owner).exists?(id: event.id)

    post read_all_owner_notifications_path
    assert_redirected_to owner_notifications_path
    assert_not Activity::Inbox.unread_for(owner: @owner).exists?(id: event.id)
    count = ActivityEventRead.where(owner_user_id: @owner.id).count
    post read_all_owner_notifications_path
    assert_response :see_other
    assert_equal count, ActivityEventRead.where(owner_user_id: @owner.id).count

    assert_no_difference("ActivityEventRead.where(owner_user_id: @owner_b.id).count") do
      post read_all_owner_notifications_path
    end
  end

  test "C2.3 revision keys are idempotent and cannot copy another owner's records" do
    conversation = @workspace.owner_ai_conversations.create!(
      title: "Fictional immutable source", scope: "owner_general", state: "active"
    )
    legacy = @workspace.activity_events.find_by!(
      kind: "conversation_created", subject_type: "OwnerAiConversation", subject_id: conversation.id
    )
    assert_equal "OwnerAiConversation:#{conversation.id}:conversation_created", legacy.event_key
    assert_difference("ActivityEvent.count", 2) do
      [1, 1, 2, 2].each do |version|
        Activity::Recorder.record!(workspace: @workspace, subject: conversation,
          kind: "conversation_created", title: "Synthetic revision #{version}",
          revision: version, metadata: { "version" => version })
      end
    end
    assert_equal [1, 2], @workspace.activity_events.where(
      subject_type: "OwnerAiConversation", subject_id: conversation.id
    ).where.not(event_key: legacy.event_key).order(:event_key).pluck(:metadata).map { |row| row.fetch("version") }

    assert_no_difference("ActivityEvent.count") do
      Activity::Recorder.record!(workspace: @workspace_b, subject: conversation,
        kind: "conversation_created", title: "Foreign", revision: 3)
      Activity::Recorder.record!(workspace: @workspace, subject: conversation,
        kind: "conversation_created", title: "Bad revision", revision: 0)
      Activity::Recorder.record!(workspace: @workspace, subject: conversation,
        kind: "conversation_created", title: "Unsafe metadata", revision: 3,
        metadata: { "private_client_answer" => "not allowed" })
    end
    assert_equal legacy.id, @workspace.activity_events.find_by!(event_key: legacy.event_key).id
  end

  test "C2.3 one settled AI reply links journal calendar and library to the authorized conversation" do
    conversation = @workspace.owner_ai_conversations.create!(
      title: "Fictional billable review", scope: "owner_general", state: "active"
    )
    ledger = AiSpendEntry.create!(
      professional_profile: @workspace.professional_profile,
      operation: OwnerAi::ConversationResponder::VERSION,
      model: "local-synthetic", request_digest: Digest::SHA256.hexdigest(SecureRandom.hex(16)),
      status: "settled", reserved_ticks: 0, charged_ticks: 0,
      result: { "conversation_id" => conversation.id }
    )
    owner_message = conversation.owner_ai_messages.create!(
      role: "owner", state: "settled", sequence: 1, body: "Explain a fictional Rails case"
    )
    conversation.owner_ai_messages.create!(
      role: "assistant", state: "settled", sequence: 2, body: "A synthetic answer.",
      parent_message: owner_message, ai_spend_entry: ledger
    )
    event = @workspace.activity_events.find_by!(
      subject_type: "AiSpendEntry", subject_id: ledger.id, kind: "ai_settled"
    )
    source = owner_ai_conversation_path(conversation)
    assert_equal source, Activity::SourceLinks.ai_conversation_path(
      workspace_id: @workspace.id, spend_entry: ledger
    )
    assert_equal source, Activity::Presenter.display(event)[:path]

    foreign = @workspace_b.owner_ai_conversations.create!(
      title: "Foreign source", scope: "owner_general", state: "active"
    )
    ledger.result = { "conversation_id" => foreign.id }
    assert_nil Activity::SourceLinks.ai_conversation_path(
      workspace_id: @workspace.id, spend_entry: ledger
    )
    ledger.reload

    login(@owner)
    assert_no_difference ["AiSpendEntry.count", "ActivityEvent.count"] do
      get owner_activity_events_path
      assert_response :success
      assert_select "a[href=?]", source, minimum: 1

      get owner_artifacts_path(kind: "ai")
      assert_response :success
      assert_select "a[href=?]", source, minimum: 1

      day = event.occurred_at.in_time_zone.to_date.iso8601
      get calendar_day_path(date: day)
      assert_response :success
      assert_select "a[href=?]", source, minimum: 1
    end

    sign_out
    login(@owner_b)
    get owner_activity_events_path
    assert_response :success
    assert_select "a[href=?]", source, count: 0
    get owner_artifacts_path(kind: "ai")
    assert_response :success
    assert_select "a[href=?]", source, count: 0
  end

  test "C2.3b3.1 invited and revoked transitions enqueue exactly once and replay without AI charges" do
    login(@owner)
    assert_difference("DomainOutboxEvent.count", 1) { issue_invitation }
    invitation = @workspace.client_request_invitations.order(:id).last
    issued = DomainOutboxEvent.find_by!(
      workspace_id: @workspace.id, source_type: "ClientRequestInvitation",
      source_id: invitation.id, source_version: 1, kind: "invitation_issued"
    )
    assert_equal "pending", issued.state
    assert_equal invitation.created_at.to_i, issued.occurred_at.to_i
    assert_not_includes issued.attributes.keys, "token_digest"
    assert_equal 1, @workspace.activity_events.where(
      event_key: "ClientRequestInvitation:#{invitation.id}:invitation_issued"
    ).count

    assert_difference("DomainOutboxEvent.count", 1) do
      invitation.update!(revoked_at: Time.current)
    end
    revoked = DomainOutboxEvent.find_by!(
      workspace_id: @workspace.id, source_type: "ClientRequestInvitation",
      source_id: invitation.id, source_version: 4, kind: "invitation_revoked"
    )
    assert_equal invitation.revoked_at.to_i, revoked.occurred_at.to_i

    assert_no_difference(["ActivityEvent.count", "AiSpendEntry.count"]) do
      result = DomainOutbox::Replayer.run!(workspace: @workspace)
      assert_equal 2, result[:delivered]
      assert_equal 0, result[:failed]
      assert_equal({ attempted: 0, delivered: 0, failed: 0 },
        DomainOutbox::Replayer.run!(workspace: @workspace))
    end
    assert_equal %w[delivered delivered],
      [issued.reload.state, revoked.reload.state]
  end

  test "C2.3b3.1 replays missing issued invitation activity from authorized source only" do
    login(@owner)
    issue_invitation
    invitation = @workspace.client_request_invitations.order(:id).last
    key = "ClientRequestInvitation:#{invitation.id}:invitation_issued"
    ActivityEvent.where(workspace_id: @workspace.id, event_key: key).delete_all

    assert_equal({ attempted: 0, delivered: 0, failed: 0 },
      DomainOutbox::Replayer.run!(workspace: @workspace_b))
    assert_no_difference("AiSpendEntry.count") do
      assert_equal 1, DomainOutbox::Replayer.run!(workspace: @workspace)[:delivered]
    end
    assert_equal 1, @workspace.activity_events.where(event_key: key).count
    assert_equal 0, @workspace_b.activity_events.where(event_key: key).count
  end

  test "activity journal automatically records an invitation once and isolates owners" do
    login(@owner)
    assert_difference "ActivityEvent.where(workspace_id: @workspace.id, kind: 'invitation_issued').count", 1 do
      issue_invitation
    end
    invitation = @workspace.client_request_invitations.order(:id).last
    event = @workspace.activity_events.find_by!(
      subject_type: "ClientRequestInvitation", subject_id: invitation.id, kind: "invitation_issued"
    )

    assert_no_difference "ActivityEvent.count" do
      2.times do
        Activity::Recorder.record!(workspace: @workspace, subject: invitation,
          kind: "invitation_issued", title: invitation.seed_title)
      end
    end

    get owner_activity_events_path
    assert_response :success
    assert_select "a[href=?]", owner_invitation_path(invitation), minimum: 1
    assert_select "a[href=?]", export_owner_activity_event_path(event), minimum: 1

    get export_owner_activity_event_path(event)
    assert_response :success
    assert_equal "text/plain", response.media_type
    payload = JSON.parse(response.body)
    assert_equal event.event_key, payload.fetch("key")
    assert_equal invitation.id, payload.fetch("subject").fetch("id")
    assert_no_match(/token_digest|seed_goal|secret_key_base/, response.body)

    sign_out
    login(@owner_b)
    get owner_activity_events_path
    assert_response :success
    assert_select "a[href=?]", owner_invitation_path(invitation), count: 0
    get export_owner_activity_event_path(event)
    assert_response :not_found
  end

  test "AI spend transitions are retained as separate immutable events" do
    entry = AiSpendEntry.create!(
      professional_profile: @workspace.professional_profile,
      operation: OwnerAi::Composer::VERSION, model: "local-test-model",
      request_digest: Digest::SHA256.hexdigest(SecureRandom.hex(16)),
      status: "reserved", reserved_ticks: 0
    )
    assert_equal 1, @workspace.activity_events.where(subject_type: "AiSpendEntry",
      subject_id: entry.id, kind: "ai_attempted").count
    entry.update!(status: "settled", charged_ticks: 0, resolved_at: Time.current)
    assert_equal 1, @workspace.activity_events.where(subject_type: "AiSpendEntry",
      subject_id: entry.id, kind: "ai_settled").count

    assert_raises(ActiveRecord::ReadOnlyError) do
      @workspace.activity_events.where(subject_type: "AiSpendEntry", subject_id: entry.id).first.destroy!
    end
  end

  test "owner can locate invitations in Workspace and Requests without a guessed URL" do
    login(@owner)
    issue_invitation
    invitation = @workspace.client_request_invitations.order(:id).last
    assert invitation

    get workspace_path
    assert_response :success
    assert_select "a[href=?]", owner_invitation_path(invitation), minimum: 1
    assert_select "a[href=?]", owner_invitations_path(anchor: "invitation-history"), minimum: 1

    get admin_project_intakes_path
    assert_response :success
    assert_select "h1", text: "Requests"
    assert_select "[data-controller='wa-requests']", count: 1
    assert_select "button[role='tab'][data-view='incoming'][aria-selected='true']", count: 1
    assert_select "button[role='tab'][data-view='outgoing'][aria-selected='false']", count: 1
    assert_select "#wa-requests-outgoing[hidden] details", minimum: 1
    assert_select "#wa-requests-outgoing a[href=?]", owner_invitation_path(invitation), minimum: 1

    get owner_cabinet_path
    assert_response :success
    assert_select "a[href=?]", owner_invitation_path(invitation), count: 0
    assert_select "header.app-header a[href=?]", admin_project_intakes_path, minimum: 1

    get owner_artifacts_path
    assert_response :success
    assert_select "a[href=?]", export_owner_artifact_path(kind: "invitation", id: invitation.id), minimum: 1
    get export_owner_artifact_path(kind: "invitation", id: invitation.id)
    assert_response :success
    assert_equal "text/plain", response.media_type
    archive = JSON.parse(response.body)
    assert_equal invitation.seed_title, archive.fetch("title")
    assert_equal "invitation", archive.fetch("type")
    refute archive.key?("token_digest")


    get root_path(start_date: invitation.created_at.in_time_zone.to_date.iso8601)
    assert_response :success
    assert_select "a[href=?]", owner_invitation_path(invitation), minimum: 1

    get calendar_day_path(date: invitation.created_at.in_time_zone.to_date.iso8601)
    assert_response :success
    assert_select "a[href=?]", owner_invitation_path(invitation), minimum: 1

    sign_out
    login(@owner_b)
    get workspace_path
    assert_response :success
    assert_select "a[href=?]", owner_invitation_path(invitation), count: 0
    get owner_artifacts_path
    assert_response :success
    assert_select "a[href=?]", export_owner_artifact_path(kind: "invitation", id: invitation.id), count: 0
    get export_owner_artifact_path(kind: "invitation", id: invitation.id)
    assert_response :not_found
    get calendar_day_path(date: invitation.created_at.in_time_zone.to_date.iso8601)
    assert_response :success
    assert_select "a[href=?]", owner_invitation_path(invitation), count: 0
  end

  test "owner invitation is scoped, one-time digest only and never lists another owner seed" do
    login(@owner)
    raw = issue_invitation
    invitation = ClientRequestInvitation.order(:id).last
    assert_equal @workspace, invitation.workspace
    assert_equal 64, raw.length
    assert_equal ClientRequestInvitation.digest_for(raw), invitation.token_digest
    refute_equal raw, invitation.token_digest
    assert_equal :invited, invitation.state
    get owner_invitations_path
    assert_response :success
    assert_select "section.wa-invite-compose form[data-controller~='wa-invitation-brief']", count: 1
    assert_select "input[data-wa-invitation-brief-target='service'][data-wa-service-search]", minimum: 1
    assert_select "#e2-invite-link", count: 0 # link available only immediately after issue
    sign_out
    login(@owner_b)
    get owner_invitations_path
    assert_response :success
    assert_select "body", text: /#{Regexp.escape(invitation.seed_title)}/, count: 0
    post revoke_owner_invitation_path(invitation)
    assert_response :not_found
  end

  test "JSON invitation issuance keeps the page and exposes one-time token only once" do
    login(@owner)
    assert_difference("ClientRequestInvitation.count", 1) do
      post owner_invitations_path, as: :json, params: {
        proposal: proposal.merge(
          brief_selections: { tasks: ["bugfix"] },
          approved_client_preview: "Please check when the fictional contact form fails.",
          share_preview: "1"
        ), service_version_ids: [@offering.published_version_id]
      }
      assert_response :created
      assert_equal "no-store", response.headers["Cache-Control"]
    end

    invitation = ClientRequestInvitation.order(:id).last
    data = response.parsed_body
    assert_equal invitation.id, data.fetch("invitation_id")
    history = Nokogiri::HTML.fragment(data.fetch("history_html"))
    assert_equal 1, history.css("[data-invitation-id='#{invitation.id}']").size
    refute_includes data.fetch("history_html"), @seed
    refute_includes data.fetch("history_html"), URI(data.fetch("url")).fragment
    assert_match(/token=[0-9a-f]{64}\z/, data.fetch("url"))
    assert_equal "Please check when the fictional contact form fails.", invitation.approved_client_preview

    get owner_invitation_path(invitation)
    assert_response :success
    assert_select ".wa-e2-entry__proposal", count: 1 do
      assert_select ".wa-e2-entry__summary", text: /fictional contact form/
      assert_select "p", text: /Owner's unverified confidential synthetic requirements/, count: 0
    end
    assert_select ".wa-invite-owner-artifact__text", text: @seed, count: 1
    assert_select "footer.wa-invite-artifact-tools", count: 1
    assert_select "footer.wa-invite-artifact-tools a[href=?]", owner_invitation_path(invitation, format: :json)
    assert_select "details.wa-invite-artifact-recover", count: 0
    get owner_invitation_path(invitation, format: :json)
    assert_response :success
    assert_match "attachment", response.headers["Content-Disposition"]
    export = JSON.parse(response.body)
    assert_nil export["token"]
    assert_equal invitation.seed_title, export["title"]
    assert_equal invitation.approved_client_preview, export["approved_client_preview"]

    sign_out
    post client_invitation_preview_path, params: { invite_token: URI(data.fetch("url")).fragment.delete_prefix("token=") }
    assert_redirected_to client_invitation_preview_path
    get client_invitation_preview_path
    assert_response :success
    assert_select "body", text: /Please check when the fictional contact form fails/
    assert_select "body", text: /Owner's unverified confidential synthetic requirements/, count: 0

    login(@client)
    assert_redirected_to client_invitation_preview_path
    post claim_client_invitation_path
    intake = @client.client_project_intakes.order(:id).last
    assert intake
    assert_equal "Please check when the fictional contact form fails.", intake.goal
    assert_equal @seed, invitation.reload.seed_goal

    get owner_invitation_path(invitation)
    assert_redirected_to sign_in_path
    get owner_invitation_path(invitation, format: :json)
    assert_redirected_to sign_in_path
  end

  test "owner can reuse a revoked invitation's structured brief without reviving its token" do
    login(@owner)
    raw = issue_invitation
    source = ClientRequestInvitation.order(:id).last
    source.update!(brief_decisions: { "deployment" => "client" })
    post revoke_owner_invitation_path(source)
    assert_redirected_to owner_invitations_path
    assert_equal :revoked, source.reload.state

    assert_no_difference("ClientRequestInvitation.count") do
      get owner_invitations_path(from_invitation_id: source.id)
      assert_response :success
      assert_select "input#proposal_seed_title[value=?]", source.seed_title
      assert_select "textarea#proposal_seed_goal", text: source.seed_goal
      assert_select "input[name='proposal[brief_selections][tasks][]'][value='bugfix'][checked]"
      assert_select "select[name='proposal[brief_decisions][deployment]'] option[value='client'][selected]"
      assert_select "input#proposal_owner_ai_entry_id"
      assert_select ".wa-invite-issued[hidden]", count: 1
    end
    assert_equal :revoked, source.reload.state
    assert_equal ClientRequestInvitation.digest_for(raw), source.token_digest

    sign_out
    login(@owner_b)
    get owner_invitations_path(from_invitation_id: source.id)
    assert_response :not_found
    get owner_invitations_path(from_invitation_id: "invalid")
    assert_response :not_found
  end


  test "CF0 expired invitation reissue links the history and creates one verified client draft" do
    login(@owner)
    original_token = issue_invitation
    source = ClientRequestInvitation.order(:id).last
    source.update!(expires_at: 1.minute.ago)

    get owner_invitations_path
    assert_response :success
    assert_select "a[href=?]", owner_invitations_path(from_invitation_id: source.id), minimum: 1
    get owner_invitations_path(from_invitation_id: source.id)
    assert_response :success
    assert_select "input[name='proposal[reissued_from_invitation_id]'][value=?]", source.id.to_s

    assert_difference("ClientRequestInvitation.count", 1) do
      post owner_invitations_path, as: :json, params: {
        proposal: proposal.merge(reissued_from_invitation_id: source.id),
        service_version_ids: [@offering.published_version_id]
      }
      assert_response :created
    end
    fresh_token = URI(response.parsed_body.fetch("url")).fragment.delete_prefix("token=")
    fresh = ClientRequestInvitation.order(:id).last
    assert_equal source.id, fresh.reissued_from_invitation_id
    assert_equal [fresh.id], source.reissued_invitations.pluck(:id)
    assert_equal :expired, source.reload.state
    assert_equal ClientRequestInvitation.digest_for(original_token), source.token_digest
    refute_equal fresh.token_digest, source.token_digest
    assert_equal :invited, fresh.state

    get owner_invitation_path(fresh)
    assert_response :success
    assert_select "a[href=?]", owner_invitation_path(source), minimum: 1

    sign_out
    post client_invitation_preview_path, params: { invite_token: original_token }
    assert_response :gone
    post client_invitation_preview_path, params: { invite_token: fresh_token }
    assert_redirected_to client_invitation_preview_path
    login(@client)
    assert_difference("ProjectIntake.count", 1) { post claim_client_invitation_path }
    intake = @client.client_project_intakes.order(:id).last
    assert_redirected_to edit_client_request_path(intake)
    get client_home_path
    assert_response :success
    assert_select "a[href=?]", edit_client_request_path(intake), minimum: 1
    assert_no_difference("ProjectIntake.count") { post claim_client_invitation_path }
  end

  test "CF0 reissue rejects forged foreign workspace sources and malformed ids" do
    login(@owner)
    issue_invitation
    source = ClientRequestInvitation.last
    sign_out
    login(@owner_b)

    [source.id.to_s, "invalid"].each do |forged_id|
      assert_no_difference("ClientRequestInvitation.count") do
        post owner_invitations_path, as: :json, params: {
          proposal: proposal.merge(reissued_from_invitation_id: forged_id),
          service_version_ids: []
        }
        assert_response :not_found
      end
    end
  end

  test "reused invitation shows saved AI draft but does not publish client preview or generate again" do
    login(@owner)
    issue_invitation
    source = ClientRequestInvitation.order(:id).last
    entry = AiSpendEntry.create!(
      professional_profile: @workspace.professional_profile,
      operation: OwnerAi::Composer::VERSION, model: "test-only-local",
      request_digest: Digest::SHA256.hexdigest(SecureRandom.hex(16)),
      status: "settled", reserved_ticks: 0, charged_ticks: 0,
      result: {
        "purpose" => "intake_questions",
        "heading" => "Questions for a fictional client",
        "draft" => "Please describe when the contact form stops working.",
        "questions" => ["What happens when you submit the form?"],
        "cautions" => ["Do not send private data."],
        "next_step" => "Review questions before sharing."
      }
    )
    source.update!(owner_ai_entry: entry)
    assert_no_difference(["AiSpendEntry.count", "ClientRequestInvitation.count"]) do
      get owner_invitations_path(from_invitation_id: source.id)
      assert_response :success
      assert_select ".wa-invite-ai__result:not([hidden])", count: 1
      assert_select "[data-wa-invitation-ai-target='heading']", text: /Questions for a fictional client/
      assert_select "[data-wa-invitation-ai-target='draft']", text: /contact form stops working/
      assert_select "[data-wa-invitation-ai-target='questions'] li", text: /submit the form/
      assert_select "textarea#proposal_approved_client_preview", text: "", count: 1
      assert_select "input#proposal_share_preview:not([checked])", count: 1
      assert_select "input#proposal_owner_ai_entry_id[value=?]", entry.id.to_s
    end
    assert_nil source.reload.approved_client_preview
    sign_out
    login(@owner_b)
    get owner_invitations_path(from_invitation_id: source.id)
    assert_response :not_found
  end

  test "only the owner can link an existing private AI record" do
    login(@owner)
    post owner_invitations_path, as: :json, params: {
      proposal: proposal, service_version_ids: []
    }
    assert_response :created
    invitation = ClientRequestInvitation.order(:id).last
    assert_nil invitation.owner_ai_entry_id

    patch attach_owner_invitation_ai_draft_path(invitation), params: { entry_id: 987_654_321 }
    assert_response :not_found
    assert_nil invitation.reload.owner_ai_entry_id

    sign_out
    login(@owner_b)
    get owner_invitation_path(invitation)
    assert_response :not_found
    patch attach_owner_invitation_ai_draft_path(invitation), params: { entry_id: 987_654_321 }
    assert_response :not_found
  end

  test "guest sees no extra preview text unless explicitly shared" do
    login(@owner)
    post owner_invitations_path, as: :json, params: {
      proposal: proposal.merge(approved_client_preview: "Owner-only draft should stay private.", share_preview: "0"),
      service_version_ids: []
    }
    assert_response :created
    assert_nil ClientRequestInvitation.last.approved_client_preview
    raw = URI(response.parsed_body.fetch("url")).fragment.delete_prefix("token=")
    sign_out
    post client_invitation_preview_path, params: { invite_token: raw }
    get client_invitation_preview_path
    assert_response :success
    assert_select "body", text: /Owner-only draft should stay private/, count: 0
  end

  test "guest sees public preview only; verified claim leads to one editable canonical intake" do
    login(@owner)
    raw = issue_invitation
    invitation = ClientRequestInvitation.order(:id).last
    sign_out

    assert_no_difference("ProjectIntake.count") do
      get client_invitation_path
      assert_response :success
      assert_select "form[action=?]", client_invitation_preview_path
      post client_invitation_preview_path, params: { invite_token: raw }
      assert_redirected_to client_invitation_preview_path
      get client_invitation_preview_path
      assert_response :success
      assert_select "body", text: /#{Regexp.escape(@seed)}/, count: 0
      assert_select "body", text: /#{Regexp.escape(@offering.published_version.title)}/
    end

    login(@client)
    assert_redirected_to client_invitation_preview_path
    get client_invitation_preview_path
    assert_response :success
    assert_select "form[action=?]", claim_client_invitation_path do
      assert_select "input[name='demo_consent']", count: 0
      assert_select "button[type='submit']", text: /Start my project request/
    end
    assert_difference("ProjectIntake.count", 1) do
      assert_difference("IntakeServiceSelection.count", 1) do
        post claim_client_invitation_path
      end
    end
    intake = @client.client_project_intakes.last
    assert_redirected_to edit_client_request_path(intake)
    assert_equal @workspace.id, intake.workspace_id
    assert_equal [@offering.published_version_id], intake.selected_service_offering_versions.pluck(:id)
    assert_equal 0, intake.client_message_count
    get client_home_path
    assert_response :success
    assert_select "a[href=?]", edit_client_request_path(intake), minimum: 1
    assert_select "a[href=?]", client_request_path(intake), count: 0
    assert_select ".wa-client-home__request .rc-status-pill", text: /#{Regexp.escape(I18n.t("e2_resume.draft", locale: :en))}/
    assert_equal 1, intake.intake_brief_revisions.count
    owner_brief = intake.latest_brief_revision
    assert_equal "owner", owner_brief.author_role
    assert_equal({ "tasks" => %w[bugfix tests], "backend" => ["rails"] }, owner_brief.selections)
    assert_equal({ "deployment" => "client" }, owner_brief.decisions)
    assert_equal "Synthetic test job", owner_brief.notes
    client_prompt = IntakeBrief::PromptContext.new(revision: owner_brief, audience: "client", locale: :ru).as_json
    owner_prompt = IntakeBrief::PromptContext.new(revision: owner_brief, audience: "owner", locale: :en).as_json
    assert_equal "client", client_prompt.fetch("audience")
    assert client_prompt.fetch("sections").first.fetch("choices").first.fetch("plain_explanation").present?
    refute owner_prompt.fetch("sections").first.fetch("choices").first.key?("plain_explanation")
    refute_includes client_prompt.to_s, invitation.token_digest
    assert_equal @client.id, invitation.reload.claimed_by_user_id
    assert_equal intake.id, invitation.project_intake_id
    get client_invitation_preview_path
    assert_response :success
    assert_select "a[href=?]", edit_client_request_path(intake)

    assert_no_difference("ProjectIntake.count") do
      post claim_client_invitation_path
      assert_redirected_to edit_client_request_path(intake)
    end
    assert_no_difference("IntakeMessage.count") do
      post submit_client_request_path(intake)
      assert_response :unprocessable_entity
    end
    patch client_request_path(intake), params: {
      project_intake: {
        title: "Client revised the test task", project_type: "rails_bugfix",
        goal: "Client now requests a synthetic form with two named acceptance scenarios."
      },
      fact_review: { title: "confirmed", project_type: "confirmed", goal: "unknown" },
      brief: {
        selections: { tasks: ["bugfix"], backend: ["rails"], frontend: ["bootstrap"] },
        decisions: { deployment: "owner" }, notes: "Please improve the mobile form first."
      }
    }
    assert_redirected_to edit_client_request_path(intake)
    assert_equal 2, intake.intake_brief_revisions.count
    assert_equal "client", intake.latest_brief_revision.author_role
    assert_equal({ "frontend" => ["bootstrap"] }, intake.latest_brief_revision.selections.slice("frontend"))
    assert_equal({ "deployment" => "owner" }, intake.latest_brief_revision.decisions)
    assert_equal "owner", intake.intake_brief_revisions.find_by!(version: 1).author_role
    assert_equal %w[bugfix tests], intake.intake_brief_revisions.find_by!(version: 1).selections.fetch("tasks")
    assert_no_difference("IntakeBriefRevision.count") do
      patch client_request_path(intake), params: {
        project_intake: { title: "Client revised the test task", project_type: "rails_bugfix",
          goal: "Client now requests a synthetic form with two named acceptance scenarios." },
        fact_review: { title: "confirmed", project_type: "confirmed", goal: "unknown" },
        brief: {
          selections: { tasks: ["bugfix"], backend: ["rails"], frontend: ["bootstrap"] },
          decisions: { deployment: "owner" }, notes: "Please improve the mobile form first."
        }
      }
      assert_redirected_to edit_client_request_path(intake)
    end
    assert_equal "Client revised the test task", intake.reload.title
    assert_equal @seed, invitation.reload.seed_goal
    assert_equal "unknown", invitation.fact_state("goal")
    assert_equal "confirmed", invitation.fact_state("title")

    assert_difference("IntakeMessage.count", 2) do
      post submit_client_request_path(intake)
    end
    assert_redirected_to client_request_path(intake)
    assert invitation.reload.submitted_at.present?
    get client_home_path
    assert_response :success
    assert_select "a[href=?]", client_request_path(intake), minimum: 1
    assert_select "a[href=?]", edit_client_request_path(intake), count: 0
    assert_equal 1, intake.client_message_count
    assert_no_difference("IntakeMessage.count") { post submit_client_request_path(intake) }
  end

  test "client discovery saves twelve editable sections as immutable versions without provider calls" do
    login(@owner)
    raw = issue_invitation
    sign_out
    post client_invitation_preview_path, params: { invite_token: raw }
    login(@client)
    post claim_client_invitation_path
    intake = @client.client_project_intakes.last
    assert intake

    get edit_client_request_path(intake)
    assert_response :success
    assert_select ".wa-scope__section", count: 12
    assert_select "textarea[name='scope[business_goal][text]']", count: 1
    assert_select "select[name='scope[estimate][responsibility]']", count: 1

    payload = {
      project_intake: { title: intake.title, project_type: intake.project_type,
                        goal: intake.goal },
      fact_review: { title: "confirmed", project_type: "confirmed", goal: "unknown" },
      scope: {
        business_goal: { text: "A form sends a confirmation message.", status: "confirmed", responsibility: "client" },
        data: { text: "", status: "unknown", responsibility: "owner" }
      }
    }
    assert_no_difference("AiSpendEntry.count") do
      assert_difference("IntakeScopeRevision.count", 1) do
        patch client_request_path(intake), params: payload
        assert_redirected_to edit_client_request_path(intake)
      end
    end
    first = intake.latest_scope_revision
    assert_equal 1, first.version
    assert_equal "client", first.author_role
    assert_equal "owner", first.answers.fetch("data").fetch("responsibility")
    assert first.readonly?

    assert_no_difference("IntakeScopeRevision.count") do
      patch client_request_path(intake), params: payload
      assert_redirected_to edit_client_request_path(intake)
    end

    payload[:scope][:business_goal][:text] = "The form confirms delivery and saves a record."
    assert_difference("IntakeScopeRevision.count", 1) do
      patch client_request_path(intake), params: payload
      assert_redirected_to edit_client_request_path(intake)
    end
    assert_equal 2, intake.latest_scope_revision.version
    assert_equal "A form sends a confirmation message.",
      intake.intake_scope_revisions.find_by!(version: 1).answers.fetch("business_goal").fetch("text")

    payload[:scope][:rogue_admin] = { text: "hidden", status: "confirmed", responsibility: "client" }
    assert_no_difference("IntakeScopeRevision.count") do
      patch client_request_path(intake), params: payload
      assert_response :unprocessable_entity
    end
    assert_equal 2, intake.latest_scope_revision.version

    post submit_client_request_path(intake)
    assert_redirected_to client_request_path(intake)
    sign_out
    login(@owner)
    get project_intake_path(intake)
    assert_response :success
    assert_select ".wa-scope-owner__item", count: 12
    assert_select ".wa-scope-owner__client", text: /The form confirms delivery/
    sign_out
    login(@owner_b)
    get project_intake_path(intake)
    assert_response :not_found
  end

  test "owner without workspace cannot view unassigned legacy requirement drafts" do
    orphan = ProjectIntake.create!(
      title: "Private unassigned synthetic intake",
      project_type: "rails_bugfix",
      goal: "A fictional request that must not be visible to unrelated owners.",
      demo_consent_at: Time.current
    )
    owner_without_workspace = make_test_owner("e24-orphan-#{SecureRandom.hex(5)}@example.test")
    assert_nil owner_without_workspace.owner_workspace

    login(owner_without_workspace)
    get owner_requirements_path(orphan)
    assert_response :not_found
    assert_no_match(/Private unassigned synthetic intake/, response.body)

    sign_out
    login(@owner)
    get owner_requirements_path(orphan)
    assert_response :not_found
  end

  test "owner creates immutable source-traced requirement candidates with stable IDs and no AI charges" do
    login(@owner)
    token = issue_invitation
    sign_out
    post client_invitation_preview_path, params: { invite_token: token }
    login(@client)
    post claim_client_invitation_path
    intake = @client.client_project_intakes.last
    assert intake

    patch client_request_path(intake), params: {
      project_intake: { title: intake.title, project_type: intake.project_type, goal: intake.goal },
      fact_review: { title: "confirmed", project_type: "confirmed", goal: "unknown" },
      scope: {
        business_goal: { text: "Visitors can submit a form.", status: "confirmed", responsibility: "client" },
        data: { text: "Store request records.", status: "unknown", responsibility: "owner" }
      }
    }
    assert_redirected_to edit_client_request_path(intake)
    post submit_client_request_path(intake)
    assert_redirected_to client_request_path(intake)
    sign_out
    login(@owner)

    get owner_requirements_path(intake)
    assert_response :success
    assert_select ".wa-req-review__item", count: 0
    assert_no_difference("AiSpendEntry.count") do
      assert_difference("IntakeRequirementSet.count", 1) do
        post owner_requirements_path(intake)
        assert_redirected_to owner_requirements_path(intake)
      end
    end
    set = intake.latest_requirement_set
    assert_equal 1, set.version
    assert set.readonly?
    assert_equal %w[R-001 R-002], set.requirements.pluck("id")
    assert_equal ["suggested"], set.requirements.map { |r| r["status"] }.uniq
    assert_equal intake.latest_scope_revision.id, set.requirements.first.dig("source", "revision_id")
    assert_equal [], set.requirements.first.fetch("acceptance_criteria")
    assert_equal "Visitors can submit a form.", set.requirements.first.fetch("statement")

    get owner_requirements_path(intake)
    assert_response :success
    assert_select ".wa-req-review__item", count: 2
    assert_no_difference("IntakeRequirementSet.count") do
      post owner_requirements_path(intake)
      assert_redirected_to owner_requirements_path(intake)
    end
    sign_out
    login(@owner_b)
    get owner_requirements_path(intake)
    assert_response :not_found
    post owner_requirements_path(intake)
    assert_response :not_found
    sign_out
    login(@client)
    get owner_requirements_path(intake)
    assert_response :not_found
  end

  test "E2.4 owner review creates immutable criteria with stale replay protection" do
    login(@owner)
    token = issue_invitation
    sign_out
    post client_invitation_preview_path, params: { invite_token: token }
    login(@client)
    post claim_client_invitation_path
    intake = @client.client_project_intakes.order(:id).last
    patch client_request_path(intake), params: {
      project_intake: { title: intake.title, project_type: intake.project_type, goal: intake.goal },
      fact_review: { title: "confirmed", project_type: "confirmed", goal: "unknown" },
      scope: { business_goal: {
        text: "Visitors submit a contact form.", status: "confirmed", responsibility: "client"
      } }
    }
    assert_redirected_to edit_client_request_path(intake)
    post submit_client_request_path(intake)
    assert_redirected_to client_request_path(intake)
    sign_out
    login(@owner)
    post owner_requirements_path(intake)
    assert_redirected_to owner_requirements_path(intake)
    original = intake.latest_requirement_set
    assert_equal 1, original.version

    get owner_requirements_path(intake)
    assert_response :success
    assert_select "textarea[name='edits[0][statement]']", count: 1
    changes = { base_version: original.version, edits: {
      "0" => { statement: "Visitors can send the contact form.",
               status: "suggested",
               acceptance_criteria: "A successful request is displayed.\nA record is stored." }
    } }
    assert_no_difference("AiSpendEntry.count") do
      assert_difference("IntakeRequirementSet.count", 1) do
        patch owner_requirements_path(intake), params: changes
        assert_redirected_to owner_requirements_path(intake)
      end
    end
    current = intake.latest_requirement_set
    assert_equal 2, current.version
    assert_equal original.intake_scope_revision_id, current.intake_scope_revision_id
    assert_equal original.requirements.first.fetch("id"), current.requirements.first.fetch("id")
    assert_equal original.requirements.first.fetch("source"), current.requirements.first.fetch("source")
    assert_equal ["A successful request is displayed.", "A record is stored."],
      current.requirements.first.fetch("acceptance_criteria")
    assert_equal [], original.reload.requirements.first.fetch("acceptance_criteria")
    assert original.readonly?

    assert_no_difference("IntakeRequirementSet.count") do
      patch owner_requirements_path(intake), params: changes
      assert_redirected_to owner_requirements_path(intake)
    end
    malicious = { base_version: current.version, edits: {
      "0" => { statement: "Tampered", status: "confirmed", acceptance_criteria: "done",
               source: { revision_id: 999 } }
    } }
    assert_no_difference("IntakeRequirementSet.count") do
      patch owner_requirements_path(intake), params: malicious
      assert_redirected_to owner_requirements_path(intake)
    end
    assert_equal 2, intake.latest_requirement_set.version

    atomic = { base_version: current.version, edits: {
      "0" => { statement: current.requirements.first.fetch("statement"),
               status: "suggested",
               acceptance_criteria: current.requirements.first.fetch("acceptance_criteria").join("\n") }
    }, new_requirement: {
      section: "business_goal",
      statement: "The form notifies the visitor after submission.",
      acceptance_criteria: "A visible success message appears."
    } }
    assert_difference("IntakeRequirementSet.count", 1) do
      patch owner_requirements_path(intake), params: atomic
      assert_redirected_to owner_requirements_path(intake)
    end
    expanded = intake.latest_requirement_set
    assert_equal 3, expanded.version
    assert_equal %w[R-001 R-002], expanded.requirements.pluck("id")
    assert_equal "business_goal", expanded.requirements.last.dig("source", "section")
    assert_equal ["A visible success message appears."],
      expanded.requirements.last.fetch("acceptance_criteria")
    assert_equal 1, current.reload.requirements.size

    # E2.4c: historical diffs are rendered from immutable saved revisions,
    # without inserting new versions, charging AI or leaking drafts to clients.
    assert_no_difference ["IntakeRequirementSet.count", "AiSpendEntry.count"] do
      get owner_requirements_path(intake)
      assert_response :success
    end
    assert_select "details[data-requirement-diff-version='2']" do
      assert_select "[data-requirement-change-id='R-001']", count: 1
      assert_select "pre", text: /Visitors can send the contact form/
      assert_select "pre", text: /A successful request is displayed/
    end
    assert_select "details[data-requirement-diff-version='3']" do
      assert_select "[data-requirement-change-id='R-002']", count: 1
      assert_select "pre", text: /The form notifies the visitor/
    end
    assert_equal [], original.reload.requirements.first.fetch("acceptance_criteria")

    sign_out
    login(@client)
    get owner_requirements_path(intake)
    assert_response :not_found
    patch owner_requirements_path(intake), params: changes
    assert_response :not_found
  end

  test "different client cannot claim, alter or view someone else's invitation draft" do
    login(@owner)
    raw = issue_invitation
    sign_out
    post client_invitation_preview_path, params: { invite_token: raw }
    login(@client)
    post claim_client_invitation_path
    intake = @client.client_project_intakes.last
    sign_out
    login(@client_b)
    get client_request_path(intake)
    assert_response :not_found
    get edit_client_request_path(intake)
    assert_response :not_found
    patch client_request_path(intake), params: { project_intake: { title: "Forgery" } }
    assert_response :not_found
    post claim_client_invitation_path
    assert_response :conflict
    assert_equal @client.id, ClientRequestInvitation.last.claimed_by_user_id
    assert_equal 1, ClientRequestInvitation.last.project_intake.intake_service_selections.count
  end

  test "expired revoked and invalid invitations do not create intakes" do
    login(@owner)
    raw = issue_invitation
    invitation = ClientRequestInvitation.last
    invitation.update!(expires_at: 1.minute.ago)
    sign_out
    assert_no_difference("ProjectIntake.count") do
      post client_invitation_preview_path, params: { invite_token: raw }
      assert_response :gone
      post client_invitation_preview_path, params: { invite_token: "a" * 64 }
      assert_response :not_found
      post client_invitation_preview_path, params: { invite_token: "wrong" }
      assert_response :not_found
    end

    login(@owner)
    raw2 = issue_invitation
    second = ClientRequestInvitation.last
    post revoke_owner_invitation_path(second)
    assert_redirected_to owner_invitations_path
    sign_out
    post client_invitation_preview_path, params: { invite_token: raw2 }
    assert_response :gone
    assert second.reload.revoked_at.present?
  end

  test "owner cannot create invitation with forged technical choices" do
    login(@owner)
    assert_no_difference("ClientRequestInvitation.count") do
      post owner_invitations_path, params: {
        proposal: proposal.merge(
          brief_selections: { tasks: ["exploit_hidden_data"] },
          brief_decisions: { deployment: "skip" }
        ),
        service_version_ids: []
      }
      assert_response :unprocessable_entity
    end
  end

  test "client cannot save forged technical taxonomy values" do
    login(@owner)
    token = issue_invitation
    sign_out
    post client_invitation_preview_path, params: { invite_token: token }
    login(@client)
    post claim_client_invitation_path
    intake = @client.client_project_intakes.last
    assert_no_difference("IntakeBriefRevision.count") do
      patch client_request_path(intake), params: {
        project_intake: { title: "Rejected edit", goal: "A fictional request updated by client", project_type: "rails_bugfix" },
        fact_review: { title: "confirmed", project_type: "confirmed", goal: "unknown" },
        brief: { selections: { backend: ["unknown_secret_framework"] }, decisions: { tasks: "skip" } }
      }
      assert_response :unprocessable_entity
    end
    refute_equal "Rejected edit", intake.reload.title
  end

  test "cross-owner published versions cannot be embedded in an owner draft" do
    login(@owner)
    other, _, _, caps = approved_profile_for(@owner_b, version: 2)
    foreign = published_service(other, caps.first)
    assert_no_difference("ClientRequestInvitation.count") do
      post owner_invitations_path, params: {
        proposal: proposal, service_version_ids: [foreign.published_version_id]
      }
      assert_response :unprocessable_entity
    end
  end

  test "invitation page exposes contextual AI controls but no generation on GET" do
    login(@owner)
    assert_no_difference("AiSpendEntry.count") do
      get owner_invitations_path
      assert_response :success
      assert_select ".wa-invite-ai[data-controller='wa-invitation-ai']", count: 1
      assert_select ".wa-invite-ai__action", count: 3
      assert_select ".wa-invite-ai__result[hidden]", count: 1
      assert_select ".wa-invite-ai button[data-wa-invitation-ai-target='generate'][disabled]", count: 1
    end
  end

  test "AI invitation endpoint rejects missing paid consent and forged purposes without charges" do
    login(@owner)
    assert_no_difference("AiSpendEntry.count") do
      post owner_invitation_ai_draft_path, as: :json, params: {
        operation: "intake_questions", paid_consent: "0",
        seed_title: "Synthetic Rails form", seed_goal: @seed
      }
      assert_response :unprocessable_entity
      assert_equal "consent_required", response.parsed_body["error"]

      post owner_invitation_ai_draft_path, as: :json, params: {
        operation: "delete_records", paid_consent: "1",
        seed_title: "Synthetic Rails form", seed_goal: @seed
      }
      assert_response :unprocessable_entity
      assert_equal "unsupported_operation", response.parsed_body["error"]
    end
  end

  test "consented invitation AI returns a private saved draft without issuing invitation" do
    login(@owner)
    entry = Struct.new(:id, :result).new(71_019, {
      "heading" => "Fictional Rails task",
      "draft" => "Investigate the Rails form problem and propose clear acceptance checks.",
      "questions" => ["When does the error appear?"],
      "cautions" => ["Do not promise completion dates."],
      "next_step" => "Review the proposed questions."
    })
    fake = Object.new
    seen = []
    fake.define_singleton_method(:generate!) do |**args|
      seen << args
      entry
    end
    assert_no_difference("ClientRequestInvitation.count") do
      OwnerAi::Composer.stub(:new, fake) do
        post owner_invitation_ai_draft_path, as: :json, params: {
          operation: "intake_questions", paid_consent: "1",
          seed_title: "Synthetic Rails form", seed_goal: @seed,
          brief_selections: { tasks: %w[bugfix tests] }
        }
      end
      assert_response :success
    end
    assert_equal 1, seen.size
    assert_equal "intake_questions", seen.first.fetch(:operation)
    assert_includes seen.first.fetch(:brief), "bugfix"
    assert_equal "Fictional Rails task", response.parsed_body["heading"]
    assert_equal owner_ai_assistant_path(entry_id: entry.id, operation: "intake_questions"),
      response.parsed_body["review_url"]
  end

  test "client cannot access owner invitation AI and disabled provider does not bill" do
    login(@client)
    assert_no_difference("AiSpendEntry.count") do
      post owner_invitation_ai_draft_path, as: :json, params: {
        operation: "intake_questions", paid_consent: "1",
        seed_title: "Synthetic Rails form", seed_goal: @seed
      }
      assert_response :redirect
    end
    sign_out
    login(@owner)
    assert_no_difference("AiSpendEntry.count") do
      post owner_invitation_ai_draft_path, as: :json, params: {
        operation: "intake_questions", paid_consent: "1",
        seed_title: "Synthetic Rails form", seed_goal: @seed
      }
      assert_response :service_unavailable
      assert_equal "provider_unavailable", response.parsed_body["error"]
    end
  end

  test "each contact participant controls only their own pause of future addressed invitations" do
    contact = WorkspaceContact.record!(workspace_id: @workspace.id, client_user_id: @client.id)
    payload = { proposal: proposal, recipient_contact_id: contact.id.to_s,
      recipient_email: @client.email, service_version_ids: [@offering.published_version_id] }
    login(@owner)
    key = SecureRandom.hex(16)
    post owner_invitations_path, params: payload.merge(delivery_key: key), as: :json
    assert_response :created
    existing = @workspace.client_request_invitations.find_by!(delivery_key: key)
    patch workspace_contact_path(contact), params: { invitation_preference: "pause" }
    assert_redirected_to workspace_contact_path(contact)
    assert contact.reload.owner_invites_paused_at
    assert_nil contact.client_invites_paused_at
    assert_no_difference("ClientRequestInvitation.count") do
      post owner_invitations_path, params: payload.merge(delivery_key: SecureRandom.hex(16)), as: :json
      assert_response :unprocessable_entity
      post owner_invitations_path, params: payload.merge(delivery_key: key), as: :json
      assert_response :created
      assert_equal existing.id, response.parsed_body["invitation_id"]
    end
    sign_out
    login(@client_b)
    patch workspace_contact_path(contact), params: { invitation_preference: "resume" }
    assert_response :not_found
    sign_out
    login(@client)
    patch workspace_contact_path(contact), params: { invitation_preference: "pause" }
    assert_redirected_to workspace_contact_path(contact)
    assert contact.reload.client_invites_paused_at
    assert contact.owner_invites_paused_at
    get addressed_client_invitation_path(existing)
    assert_response :success
    sign_out
    login(@owner)
    patch workspace_contact_path(contact), params: { invitation_preference: "resume" }
    assert_redirected_to workspace_contact_path(contact)
    assert_nil contact.reload.owner_invites_paused_at
    assert contact.client_invites_paused_at
    assert_no_difference("ClientRequestInvitation.count") do
      post owner_invitations_path, params: payload.except(:recipient_contact_id).merge(delivery_key: SecureRandom.hex(16)), as: :json
      assert_response :unprocessable_entity
    end
    sign_out
    login(@client)
    patch workspace_contact_path(contact), params: { invitation_preference: "resume" }
    assert_redirected_to workspace_contact_path(contact)
    refute contact.reload.invitations_paused?
    assert_equal :invited, existing.reload.state
  end

  test "owner live request projection preserves workspace scope" do
    invite = @workspace.client_request_invitations.create!(
      seed_title: "Synthetic scoped outgoing", seed_project_type: "rails_bugfix",
      seed_goal: @seed, recipient_user: @client, delivery_key: SecureRandom.hex(16),
      service_version_ids: [], expires_at: 48.hours.from_now,
      token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32))
    )
    foreign = @workspace_b.client_request_invitations.create!(
      seed_title: "Foreign scoped outgoing", seed_project_type: "rails_bugfix",
      seed_goal: @seed, service_version_ids: [], expires_at: 48.hours.from_now,
      token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32))
    )
    login(@owner)
    get workspace_badges_path(participant: @owner.id, requests: "owner")
    assert_response :success
    projection = response.parsed_body.fetch("requests")
    assert_includes projection.fetch("html"), "data-owner-invitation-id=\"#{invite.id}\""
    refute_includes projection.fetch("html"), "data-owner-invitation-id=\"#{foreign.id}\""
    get workspace_badges_path(participant: @owner.id, requests: "owner", requests_revision: projection.fetch("revision"))
    assert_response :success
    refute response.parsed_body.fetch("requests").key?("html")
    sign_out
    login(@client)
    get workspace_badges_path(participant: @client.id, requests: "owner")
    assert_response :success
    refute response.parsed_body.key?("requests")
  end

  test "owner intake routes and live lists exclude private invitation drafts until submission" do
    invite = @workspace.client_request_invitations.create!(
      seed_title: "Synthetic private draft boundary", seed_project_type: "rails_bugfix",
      seed_goal: @seed, recipient_user: @client, delivery_key: SecureRandom.hex(16),
      service_version_ids: [], expires_at: 48.hours.from_now,
      token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32))
    )
    intake = OwnerInvitations::Claim.call(invitation: invite, client: @client)
    intake.update!(title: "Private synthetic unsent title", goal: "Private synthetic unsent client requirements")
    login(@owner)
    get admin_project_intakes_path
    assert_response :success
    assert_select "[data-owner-request-id='#{intake.id}']", count: 0
    get workspace_badges_path(participant: @owner.id, requests: "owner")
    assert_response :success
    refute_includes response.parsed_body.dig("requests", "html"), intake.title
    get project_intake_path(intake)
    assert_response :not_found
    get edit_spec_admin_project_intake_path(intake)
    assert_response :not_found
    get owner_requirements_path(intake)
    assert_response :not_found
    post owner_requirements_path(intake)
    assert_response :not_found
    sign_out
    login(@client)
    get edit_client_request_path(intake)
    assert_response :success
    invite.update!(client_fact_reviews: { "title" => "confirmed", "project_type" => "confirmed", "goal" => "confirmed" })
    post submit_client_request_path(intake)
    assert_redirected_to client_request_path(intake)
    sign_out
    login(@owner)
    get project_intake_path(intake)
    assert_response :success
    get workspace_badges_path(participant: @owner.id, requests: "owner")
    assert_response :success
    assert_includes response.parsed_body.dig("requests", "html"), intake.title
  end

  test "owner journal notifications calendar and exports hide unsent client draft history" do
    invite = @workspace.client_request_invitations.create!(
      seed_title: "Safe synthetic owner proposal", seed_project_type: "rails_bugfix",
      seed_goal: @seed, recipient_user: @client, delivery_key: SecureRandom.hex(16),
      service_version_ids: [], expires_at: 48.hours.from_now,
      token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32))
    )
    intake = OwnerInvitations::Claim.call(invitation: invite, client: @client)
    intake_event = @workspace.activity_events.find_by!(
      subject_type: "ProjectIntake", subject_id: intake.id, kind: "intake_created"
    )

    login(@client)
    patch client_request_path(intake), params: {
      project_intake: { title: "Private synthetic unsent title",
        project_type: intake.project_type, goal: "Private synthetic unsent customer answers" },
      fact_review: { title: "confirmed", project_type: "confirmed", goal: "confirmed" },
      scope: { business_goal: { text: "Confidential client-only draft details.",
        status: "confirmed", responsibility: "client" } }
    }
    assert_redirected_to edit_client_request_path(intake)
    scope = intake.latest_scope_revision
    scope_event = @workspace.activity_events.find_by!(
      subject_type: "IntakeScopeRevision", subject_id: scope.id, kind: "scope_revision_saved"
    )
    hidden_ids = [intake_event.id, scope_event.id]
    assert_empty ActivityEvent.visible_for_owner.where(id: hidden_ids).pluck(:id)

    sign_out
    login(@owner)
    get owner_activity_events_path
    assert_response :success
    assert_select "a[href=?]", export_owner_activity_event_path(intake_event), count: 0
    assert_select "a[href=?]", export_owner_activity_event_path(scope_event), count: 0
    get export_owner_activity_event_path(intake_event)
    assert_response :not_found
    get export_owner_activity_event_path(scope_event)
    assert_response :not_found

    get owner_notifications_path(filter: "all")
    assert_response :success
    assert_select "article[data-owner-notification-id='#{intake_event.id}']", count: 0
    assert_select "article[data-owner-notification-id='#{scope_event.id}']", count: 0
    post read_owner_notification_path(scope_event)
    assert_response :not_found
    assert_equal 0, ActivityEventRead.where(activity_event_id: hidden_ids).count
    get workspace_badges_path(participant: @owner.id, notifications: "all")
    assert_response :success
    feed = response.parsed_body.fetch("notifications").fetch("html")
    refute_includes feed, "Private synthetic unsent title"
    refute_includes feed, "data-owner-notification-id=\"#{scope_event.id}\""

    day = intake.created_at.in_time_zone.to_date.iso8601
    get calendar_day_path(date: day)
    assert_response :success
    assert_select "a[href=?]", project_intake_path(intake), count: 0
    assert_select "a[href=?]", owner_requirements_path(intake), count: 0
    get admin_project_intakes_path
    assert_response :success
    assert_select "a[href=?]", project_intake_path(intake), count: 0
    get export_owner_artifact_path(kind: "invitation", id: invite.id)
    assert_response :success
    assert_nil JSON.parse(response.body).fetch("content").fetch("linked_intake_id")

    sign_out
    login(@client)
    post submit_client_request_path(intake)
    assert_redirected_to client_request_path(intake)
    assert_equal hidden_ids.sort,
      ActivityEvent.visible_for_owner.where(id: hidden_ids).pluck(:id).sort

    sign_out
    login(@owner)
    get owner_activity_events_path
    assert_response :success
    assert_select "a[href=?]", export_owner_activity_event_path(intake_event), minimum: 1
    get owner_notifications_path(filter: "all")
    assert_response :success
    assert_select "article[data-owner-notification-id='#{scope_event.id}']", minimum: 1
    get calendar_day_path(date: day)
    assert_response :success
    assert_select "a[href=?]", project_intake_path(intake), minimum: 1
  end

  test "badge snapshot is read only and scoped to the authenticated participant" do
    get workspace_badges_path(participant: @owner.id)
    assert_response :not_found
    login(@owner)
    post owner_invitations_path, as: :json, params: { proposal: proposal,
      recipient_email: @client.email, delivery_key: SecureRandom.hex(16),
      service_version_ids: [@offering.published_version_id] }
    assert_response :created
    invite = @workspace.client_request_invitations.order(:id).last
    get workspace_badges_path(participant: @owner.id)
    assert_response :success
    assert_equal "owner", response.parsed_body.fetch("role")
    assert_equal %w[owner_activity owner_requests], response.parsed_body.fetch("badges").keys.sort
    get workspace_badges_path(participant: @owner.id, notifications: "all")
    assert_response :success
    owner_feed = response.parsed_body.fetch("notifications")
    assert_includes owner_feed.fetch("html"), invite.seed_title
    assert_includes owner_feed.fetch("html"), "data-owner-notification-id"
    get workspace_badges_path(participant: @owner.id, notifications: "all", notifications_revision: owner_feed.fetch("revision"))
    assert_response :success
    refute response.parsed_body.fetch("notifications").key?("html")
    assert_equal 0, ActivityEventRead.where(owner_user_id: @owner.id).count
    sign_out
    login(@client_b)
    get workspace_badges_path(participant: @client.id)
    assert_response :not_found
    get workspace_badges_path(participant: @client_b.id)
    assert_response :success
    assert_equal "client", response.parsed_body.fetch("role")
    assert_equal 0, response.parsed_body.dig("badges", "client_invites", "count")
    get workspace_badges_path(participant: @client_b.id, requests: "client")
    assert_response :success
    refute_includes response.parsed_body.dig("requests", "html"), invite.seed_title
    sign_out
    login(@client)
    assert_no_difference(["ActivityEvent.count", "ProjectIntake.count"]) do
      get workspace_badges_path(participant: @client.id)
      assert_response :success
      assert_includes response.headers["Cache-Control"], "no-store"
      assert_equal ["client_invites"], response.parsed_body.fetch("badges").keys
      assert_equal 1, response.parsed_body.dig("badges", "client_invites", "count")
      get workspace_badges_path(participant: @client.id, requests: "client")
      assert_response :success
      lists = response.parsed_body.fetch("requests")
      assert_includes lists.fetch("html"), "data-client-invitation-id=\"#{invite.id}\""
      refute_includes lists.fetch("html"), @seed
      get workspace_badges_path(participant: @client.id, requests: "client", requests_revision: lists.fetch("revision"))
      assert_response :success
      refute response.parsed_body.fetch("requests").key?("html")
      assert_nil invite.reload.recipient_read_at
      get workspace_badges_path(participant: @client.id, notifications: "unread")
      assert_response :success
      feed = response.parsed_body.fetch("notifications")
      assert_includes feed.fetch("html"), "data-client-notification-id=\"#{invite.id}\""
      refute_includes feed.fetch("html"), @seed
      get workspace_badges_path(participant: @client.id, notifications: "unread", notifications_revision: feed.fetch("revision"))
      assert_response :success
      refute response.parsed_body.fetch("notifications").key?("html")
      assert_nil invite.reload.recipient_read_at
    end
    post read_addressed_client_invitation_path(invite)
    assert_redirected_to addressed_client_invitation_path(invite)
    get workspace_badges_path(participant: @client.id)
    assert_response :success
    assert_equal 0, response.parsed_body.dig("badges", "client_invites", "count")
  end

  test "contact cards and recipient identity are isolated across both roles" do
    login(@owner)
    key = SecureRandom.hex(16)
    payload = { proposal: proposal, recipient_email: @client.email, delivery_key: key,
      service_version_ids: [@offering.published_version_id] }
    post owner_invitations_path, params: payload, as: :json
    assert_response :created
    invite = @workspace.client_request_invitations.find_by!(delivery_key: key)
    contact = @workspace.workspace_contacts.find_by!(client_user: @client)
    get workspace_contact_path(contact)
    assert_response :success
    assert_select "a[href=?]", owner_invitation_path(invite), count: 1
    get owner_invitations_path(contact_id: contact.id)
    assert_response :success
    assert_select "input#recipient_email[value=?]", @client.email, count: 1
    assert_select "select#known_contact option[selected][value=?]", contact.id.to_s, count: 1
    sign_out
    login(@owner_b)
    get workspace_contact_path(contact)
    assert_response :not_found
    get owner_invitations_path(contact_id: contact.id)
    assert_response :not_found
    assert_no_difference("ClientRequestInvitation.count") do
      post owner_invitations_path, params: payload.merge(recipient_contact_id: contact.id.to_s), as: :json
      assert_response :unprocessable_entity
    end
    sign_out
    login(@client_b)
    get workspace_contact_path(contact)
    assert_response :not_found
    sign_out
    login(@client)
    get workspace_contact_path(contact)
    assert_response :success
    assert_select "a[href=?]", addressed_client_invitation_path(invite), count: 1
    refute_includes response.body, @seed

  end

  test "addressed delivery is recipient scoped idempotent and excludes private seed" do
    login(@owner)
    key = SecureRandom.hex(16)
    payload = { proposal: proposal.merge(brief_notes: "Private owner note"),
      recipient_email: @client.email, delivery_key: key, service_version_ids: [@offering.published_version_id] }
    assert_difference("ClientRequestInvitation.count", 1) do
      post owner_invitations_path, params: payload, as: :json
      assert_response :created
      refute response.parsed_body.key?("url")
    end
    invite = @workspace.client_request_invitations.find_by!(delivery_key: key)
    assert_equal @client.id, invite.recipient_user_id
    assert_equal 1, @workspace.workspace_contacts.where(client_user: @client).count
    assert_equal 0, @workspace_b.workspace_contacts.where(client_user: @client).count
    contact = @workspace.workspace_contacts.find_by!(client_user: @client)
    get owner_invitations_path(from_invitation_id: invite.id)
    assert_response :success
    assert_select "details[data-wa-invitation-issue-target='editor'][open]", count: 0
    assert_select "select#known_contact option[value=?]", contact.id.to_s, count: 1
    assert_select "select#known_contact option[data-email=?]", @client_b.email, count: 0
    assert_select "[data-wa-invitation-issue-target='previewText']", text: "", count: 1
    assert_no_difference("ClientRequestInvitation.count") do
      post owner_invitations_path, params: payload.merge(recipient_contact_id: contact.id.to_s, recipient_email: @client_b.email), as: :json
      assert_response :created
      assert_equal invite.id, response.parsed_body["invitation_id"]
    end
    sign_out
    login(@client_b)
    get addressed_client_invitations_path
    assert_response :success
    refute_includes response.body, invite.seed_title
    get client_notifications_path(filter: "all")
    assert_response :success
    assert_select "[data-client-notification-id=?]", invite.id.to_s, count: 0
    get addressed_client_invitation_path(invite)
    assert_response :not_found
    post read_addressed_client_invitation_path(invite)
    assert_response :not_found
    post claim_addressed_client_invitation_path(invite)
    assert_response :not_found
    get client_calendar_day_path(date: invite.created_at.in_time_zone.to_date.iso8601)
    assert_response :success
    assert_select "[data-client-event='received'] a[href=?]", addressed_client_invitation_path(invite), count: 0
    refute_includes response.body, invite.seed_title
    sign_out
    login(@client)
    assert_equal 1, ClientRequestInvitation.unread_addressed_to(@client).count
    get client_notifications_path
    assert_response :success
    assert_select "[data-client-notification-id=?]", invite.id.to_s, count: 1
    assert_nil invite.reload.recipient_read_at
    date = invite.created_at.in_time_zone.to_date.iso8601
    assert_no_difference(["ProjectIntake.count", "ActivityEvent.count"]) do
      get client_calendar_path(date: date)
      assert_response :success
      assert_select "a[data-client-calendar-date=?]", date, count: 1
      get client_calendar_day_path(date: date)
      assert_response :success
      assert_select "[data-client-event='received'] a[href=?]", addressed_client_invitation_path(invite), count: 1
      refute_includes response.body, @seed
      get client_calendar_day_path(date: "2026-02-30")
      assert_response :bad_request
    end
    get addressed_client_invitation_path(invite)
    assert_response :success
    refute_includes response.body, @seed
    assert_nil invite.reload.recipient_read_at
    post read_addressed_client_invitation_path(invite)
    assert_redirected_to addressed_client_invitation_path(invite)
    assert_equal 0, ClientRequestInvitation.unread_addressed_to(@client).count
    get client_notifications_path
    assert_response :success
    assert_select "[data-client-notification-id=?]", invite.id.to_s, count: 0
    get client_notifications_path(filter: "all")
    assert_response :success
    assert_select "[data-client-notification-id=?]", invite.id.to_s, count: 1
    assert_difference("ProjectIntake.count", 1) do
      post claim_addressed_client_invitation_path(invite)
      assert_response :see_other
    end
    intake = invite.reload.project_intake
    assert_equal 1, @workspace.workspace_contacts.where(client_user: @client).count
    refute_equal @seed, intake.goal
    get edit_client_request_path(intake)
    assert_response :success
    refute_includes response.body, @seed
    refute_includes response.body, "Private owner note"
    get client_request_path(intake)
    assert_response :success
    refute_includes response.body, @seed
    refute_includes response.body, "Private owner note"
    # Calendar contains only explicit client messages and published specifications.
    intake.intake_messages.create!(role: "client", body: "Synthetic clarification")
    intake.intake_messages.create!(role: "assistant", body: "Private automated acknowledgement")
    document = { "summary" => "Synthetic specification", "goals" => [], "deliverables" => [],
      "acceptance_criteria" => [], "unknowns" => [], "exclusions" => [], "milestones" => [] }
    intake.intake_spec_versions.create!(version: 1, source: "human", document: document)
    published = intake.intake_spec_versions.create!(version: 2, source: "human", document: document,
      owner_approved_at: Time.current, client_reviewed_at: Time.current)
    get client_calendar_day_path(date: Time.zone.today.iso8601)
    assert_response :success
    assert_select "[data-client-event='message'] a[href=?]", client_request_path(intake), count: 1
    assert_select "[data-client-event='spec_published'] a[href=?]", client_request_path(intake), count: 1
    assert_select "[data-client-event='spec_reviewed'] a[href=?]", client_request_path(intake), count: 1
    refute_includes response.body, "Private automated acknowledgement"
    refute_includes response.body, document["summary"]
    sign_out
    login(@client_b)
    get client_calendar_day_path(date: published.owner_approved_at.in_time_zone.to_date.iso8601)
    assert_response :success
    assert_select "a[href=?]", client_request_path(intake), count: 0
    sign_out
    login(@client)

    assert_no_difference("ProjectIntake.count") do
      post claim_addressed_client_invitation_path(invite)
      assert_response :see_other
    end
  end

  test "bound addressed document is recipient-only, lossless and fails closed on integrity drift" do
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace,
      allow_private_classifications: true)
    draft = @workspace.invitation_draft_sessions.create!(
      creation_key: SecureRandom.hex(16), title: "Synthetic approved document",
      goal: @seed, locale: "en", state: "ready")
    row = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version,
      context: context, payload: { "title" => draft.title, "blocks" => (1..3).map { |n|
        { "id" => "R-#{n}", "section" => "scope", "status" => "proposed",
          "human" => "Client approved synthetic text #{n} " + "A" * 460,
          "technical" => "Reviewed technical text #{n} " + "B" * 460, "evidence_ids" => [] }
      } })
    invitation = InvitationDraft::AddressedDelivery.call(owner: @owner, draft: draft,
      recipient_id: @client.id, revision: draft.reload.lock_version,
      document_number: row.number, package_digest: row.package_digest,
      client_digest: row.client_digest, project_type: "rails_bugfix",
      delivery_key: SecureRandom.hex(16), share_approved: true)
    path = addressed_client_invitation_path(invitation)
    get path
    assert_redirected_to sign_in_path

    login(@client_b)
    get path
    assert_response :not_found
    refute_includes response.body, "Client approved synthetic text"
    sign_out
    login(@owner_b)
    get path
    assert_redirected_to sign_in_path
    refute_includes response.body, "Client approved synthetic text"
    sign_out
    login(@client)
    assert_operator row.client_document.length, :>, 1200
    assert_no_difference ["AiSpendEntry.count", "ProjectIntake.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
      get path
      assert_response :success
      assert_includes response.headers.fetch("Cache-Control"), "no-store"
      assert_equal "noindex, nofollow", response.headers["X-Robots-Tag"]
      assert_select ".wa-client-document .wa-inv-workspace__requirement", count: 3
      assert_select ".wa-client-document details:not([open]) pre[hidden][data-approved-client-document]", count: 1
      assert_select ".wa-client-document .wa-inv-workspace__paper", count: 1
      assert_equal row.client_document, css_select(".wa-client-document pre").first.text
      refute_includes response.body, @seed
      refute_includes response.body, row.owner_digest
      refute_includes response.body, row.context_digest
      assert_nil invitation.reload.recipient_read_at
    end

    # Simulate a corrupt stored approval digest in a disposable test transaction;
    # application-level mutation remains rejected by the existing model tests.
    invitation.update_columns(approved_document_digest: "f" * 64)
    assert_no_difference ["ProjectIntake.count", "AiSpendEntry.count", "DomainOutboxEvent.count"] do
      get path
      assert_response :conflict
      refute_includes response.body, "Client approved synthetic text"
      post claim_addressed_client_invitation_path(invitation)
      assert_response :conflict
      refute_includes response.body, "Client approved synthetic text"
    end
    assert_nil invitation.reload.claimed_at
    assert_nil invitation.recipient_read_at
  end

  test "bound invitation keeps exact lineage through claim edit and submit once" do
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace,
      allow_private_classifications: true)
    draft = @workspace.invitation_draft_sessions.create!(
      creation_key: SecureRandom.hex(16), title: "Synthetic bound request", goal: @seed, locale: "en", state: "ready")
    row = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version,
      context: context, payload: { "title" => draft.title, "blocks" => [{
        "id" => "R-1", "section" => "scope", "status" => "proposed",
        "human" => "Synthetic approved proposal", "technical" => "Review form validation.", "evidence_ids" => []
      }] })
    initial_projection = Activity::SavedTaskRevision.for(workspace: @workspace)
    foreign_projection = Activity::SavedTaskRevision.for(workspace: @workspace_b)
    invitation = InvitationDraft::AddressedDelivery.call(owner: @owner, draft: draft,
      recipient_id: @client.id, revision: draft.reload.lock_version, document_number: row.number,
      package_digest: row.package_digest, client_digest: row.client_digest,
      project_type: "rails_bugfix", delivery_key: SecureRandom.hex(16), share_approved: true)
    issued_projection = Activity::SavedTaskRevision.for(workspace: @workspace)
    refute_equal initial_projection, issued_projection
    assert_equal foreign_projection, Activity::SavedTaskRevision.for(workspace: @workspace_b)
    login(@client)
    assert_no_difference "AiSpendEntry.count" do
      assert_difference "ProjectIntake.count", 1 do
        post claim_addressed_client_invitation_path(invitation)
        assert_response :see_other
      end
      claimed_projection = Activity::SavedTaskRevision.for(workspace: @workspace)
      refute_equal issued_projection, claimed_projection
      intake = invitation.reload.project_intake
      assert_equal @client.id, intake.client_user_id
      assert_equal @workspace.id, intake.workspace_id
      refute_includes intake.goal, @seed
      assert_no_difference "ProjectIntake.count" do
        post claim_addressed_client_invitation_path(invitation)
        assert_redirected_to edit_client_request_path(intake)
      end
      get edit_client_request_path(intake)
      assert_response :success
      assert_select ".wa-client-document .wa-inv-workspace__requirement", count: 1
      assert_select ".wa-client-document details:not([open]) pre[hidden][data-approved-client-document]", count: 1
      assert_select ".wa-client-document .wa-inv-workspace__paper", count: 1
      assert_equal row.client_document, css_select("[data-approved-client-document]").first.text
      refute_includes response.body, @seed
      assert_includes response.headers.fetch("Cache-Control"), "no-store"
      assert_no_difference "IntakeMessage.count" do
        post submit_client_request_path(intake)
        assert_response :unprocessable_entity
      end
      assert_select "#contextual-decision-form input[type=radio][checked]", count: 0
      assert_select "textarea[name='project_intake[goal]']", count: 0
      assert_select "textarea[name='note'][maxlength='200'][rows='1'][data-wa-autogrow-smooth-value='true']", count: 1
      assert_select ".wa-contextual-note > i.bi-chat-left-text[aria-hidden='true']", count: 1
      assert_select "[data-contextual-progress] .visually-hidden", count: 1
      assert_select "#contextual-decisions .wa-client-form__section-head .rc-hint", count: 0
      assert_select ".wa-client-document .wa-inv-workspace__requirement > .wa-inv-workspace__document-field:nth-child(2) > strong", count: 0
      refute_includes response.body, I18n.t("e2.owner_seed_warning")
      assert_equal row.client_document, css_select("[data-approved-client-document]").first.text
      service = Intake::ContextualDiscovery.new(intake: intake, client: @client)
      plan = service.plan
      question = plan.fetch("questions").first
      assert_no_difference ["IntakeAnswer.count", "IntakeAnswerRevision.count"] do
        get edit_client_request_path(intake), params: { review: "1" }
        assert_response :success
        assert_select "[data-contextual-progress-track][aria-valuenow='0'][aria-valuemax='1']", count: 1
        assert_select "#contextual-decision-form", count: 0
        assert_select "input[name=review_digest]", count: 0
        assert_select "details.wa-contextual-decisions-list[open]", count: 1
        get edit_client_request_path(intake, question_id: question.fetch("id"))
        assert_response :success
        assert_select "#contextual-decision-form", count: 1
        assert_select "[data-contextual-progress-track] .is-complete", count: 0
      end
      assert_no_difference "IntakeAnswer.count" do
        patch client_request_path(intake), params: {
          project_intake: { title: "Synthetic bypass", project_type: "rails_bugfix", goal: "Legacy bypass attempt" },
          fact_review: { title: "confirmed", project_type: "confirmed", goal: "confirmed" }
        }
        assert_response :unprocessable_entity
      end
      assert_difference ["IntakeAnswer.count", "IntakeAnswerRevision.count"], 1 do
        patch client_request_path(intake), params: {
          context_digest: plan.fetch("digest"), question_id: question.fetch("id"),
          option_id: "delegate", note: "Synthetic client revision", base_revision: "0"
        }
        assert_response :see_other
      end
      get edit_client_request_path(intake)
      assert_response :success
      assert_select "[data-contextual-progress] strong", text: "1 / 1"
      assert_select "input[name=review_digest]", count: 1
      assert_select "details.wa-contextual-decisions-list[open][data-controller='wa-accordion'] > summary" do
        assert_select ".wa-record-row__icon > i.bi-clipboard-check[aria-hidden='true']", count: 1
        assert_select ".wa-contextual-decisions-list__title", text: I18n.t("contextual_intake.all_decisions")
        assert_select "i.bi-chevron-down[aria-hidden='true']", count: 1
      end
      assert_select ".wa-contextual-submit > p.rc-hint", count: 0
      assert_select ".wa-contextual-submit details.wa-contextual-submit__info:not([open]) p", text: I18n.t("contextual_intake.submit_hint")
      receipt_digest = Intake::ContextualDiscovery.receipt_digest(service.review)
      assert_no_difference ["IntakeAnswer.count", "IntakeAnswerRevision.count"] do
        patch client_request_path(intake), params: { context_digest: plan.fetch("digest"), question_id: question.fetch("id"),
          option_id: "retain", note: "Stale overwrite", base_revision: "0" }
        assert_response :conflict
      end
      get edit_client_request_path(intake, question_id: question.fetch("id"))
      assert_select "input[name=option_id][value=delegate][checked]", count: 1
      assert_select "textarea[name=note]", text: "Synthetic client revision"
      assert_no_difference "IntakeMessage.count" do
        post submit_client_request_path(intake), params: { review_digest: "0" * 64 }
        assert_response :unprocessable_entity
      end
      assert_equal row.id, invitation.reload.invitation_draft_revision_id
      refute ProjectIntake.submitted_for_owner.exists?(id: intake.id)
      assert_equal claimed_projection, Activity::SavedTaskRevision.for(workspace: @workspace),
        "private client edits cannot change an owner projection marker"
      assert_equal foreign_projection, Activity::SavedTaskRevision.for(workspace: @workspace_b)
      sign_out
      login(@owner)
      get project_intake_path(intake)
      assert_response :not_found
      get owner_requirements_path(intake, format: :json)
      assert_response :not_found
      post owner_requirements_path(intake, format: :json), params: { receipt_digest: "a" * 64 }
      assert_response :not_found
      get workspace_path
      assert_response :success
      assert_select "[data-wa-saved-task-surface='workspace'][data-wa-saved-task-revision=?]", claimed_projection
      assert_select "a[href=?]", project_intake_path(intake), count: 0
      assert_select ".ws-hub-metric strong" do |metrics|
        assert_equal "0", metrics[1].text
      end
      refute_includes response.body, "Synthetic client revision"
      get owner_invitation_path(invitation)
      assert_response :success
      assert_equal row.client_document, css_select(".wa-e2-entry__summary p").first.text
      assert_select "a[href=?]", owner_invitation_composer_path(draft_id: draft.id), minimum: 1
      get owner_invitation_path(invitation, format: :json)
      assert_response :success
      receipt = JSON.parse(response.body)
      assert_equal row.client_document, receipt.fetch("approved_client_preview")
      assert_equal row.client_digest, receipt.fetch("client_digest")
      refute_includes response.body, "Synthetic client revision"
      get export_owner_artifact_path(kind: "invitation", id: invitation.id)
      assert_response :success
      artifact = JSON.parse(response.body)
      assert_equal row.client_document, artifact.dig("content", "approved_client_preview")
      assert_nil artifact.dig("content", "linked_intake_id")
      get owner_artifacts_path(kind: "invitation")
      assert_response :success
      assert_includes response.body, "Synthetic approved proposal"
      refute_includes response.body, "Synthetic client revision"
      get workspace_badges_path(participant: @owner.id, requests: "owner", saved_tasks: "1"), as: :json
      assert_response :success
      payload = JSON.parse(response.body)
      assert_equal claimed_projection, payload.fetch("saved_tasks_revision")
      assert_equal 0, payload.dig("badges", "owner_requests", "count")
      refute_includes payload.dig("requests", "html"), "Synthetic client revision"
      sign_out
      login(@client_b)
      get edit_client_request_path(intake)
      assert_response :not_found
      patch client_request_path(intake), params: { context_digest: plan.fetch("digest"), question_id: question.fetch("id"),
        option_id: "retain", note: "", base_revision: "1" }
      assert_response :not_found
      post submit_client_request_path(intake)
      assert_response :not_found
      sign_out
      login(@client)

      # Corruption is injected only in the disposable test transaction.
      invitation.update_columns(approved_document_digest: "f" * 64)
      assert_no_difference ["IntakeMessage.count", "DomainOutboxEvent.count"] do
        post submit_client_request_path(intake)
        assert_response :conflict
        get edit_client_request_path(intake)
        assert_response :conflict
      end
      assert_nil invitation.reload.submitted_at
      invitation.update_columns(approved_document_digest: row.client_digest)
      assert_difference "IntakeMessage.count", 2 do
        post submit_client_request_path(intake), params: { review_digest: receipt_digest }
        assert_redirected_to client_request_path(intake)
      end
      get client_request_path(intake)
      assert_response :success
      assert_includes response.headers.fetch("Cache-Control"), "no-store"
      assert_select "[data-submitted-contextual-decisions]", text: /Synthetic client revision/
      assert_select "header[data-wa-banner=standard] h1.visually-hidden", text: intake.title
      assert_select "header .wa-banner__path", text: /#{Regexp.escape(intake.title)}/
      assert_select ".wa-detail-shell__main #client-request-description[data-submitted-contextual-decisions]", count: 1
      assert_select ".wa-detail-shell__main #client-request-proposal details.wa-client-request__proposal:not([open])", count: 1
      assert_equal row.client_document, css_select("[data-approved-client-document]").first.text
      assert_select ".wa-client-request__proposal > summary .wa-record-row__icon", count: 1
      assert_select ".wa-client-request__proposal > summary .wa-client-request__proposal-chevron", count: 1
      assert_select "[data-submitted-contextual-decisions] .rc-hint", count: 0
      assert_select ".wa-client-request__safety", count: 0
      assert_select ".wa-client-request__reply-info:not([open]) p", text: I18n.t("client_requests.demo_warning")
      refute_includes response.body, I18n.t("e2.owner_seed_warning")
      submitted_projection = Activity::SavedTaskRevision.for(workspace: @workspace)
      refute_equal claimed_projection, submitted_projection
      assert_no_difference ["IntakeMessage.count", "ProjectIntake.count", "DomainOutboxEvent.count"] do
        post submit_client_request_path(intake)
        assert_redirected_to client_request_path(intake)
      end
      assert_equal submitted_projection, Activity::SavedTaskRevision.for(workspace: @workspace)
      assert_equal foreign_projection, Activity::SavedTaskRevision.for(workspace: @workspace_b)
      assert_equal row.id, invitation.reload.invitation_draft_revision_id
      assert_equal row.client_digest, invitation.approved_document_digest
      assert_equal 1, DomainOutboxEvent.where(source_type: "ClientRequestInvitation",
        source_id: invitation.id, kind: "invitation_submitted").count
      assert ProjectIntake.submitted_for_owner.exists?(id: intake.id)
      sign_out
      login(@owner)
      get workspace_path
      assert_response :success
      assert_select "[data-wa-saved-task-surface='workspace'][data-wa-saved-task-revision=?]", submitted_projection
      assert_select "a[href=?]", project_intake_path(intake), minimum: 1
      assert_select ".ws-hub-metric strong" do |metrics|
        assert_equal "1", metrics[1].text
      end
      assert_includes response.body, draft.title
      get workspace_badges_path(participant: @owner.id, requests: "owner", saved_tasks: "1"), as: :json
      assert_response :success
      payload = JSON.parse(response.body)
      assert_equal submitted_projection, payload.fetch("saved_tasks_revision")
      assert_equal 1, payload.dig("badges", "owner_requests", "count")
      assert_includes payload.dig("requests", "html"), draft.title
      get owner_notifications_path(filter: "all")
      assert_response :success
      event = @workspace.activity_events.find_by!(subject_type: "ClientRequestInvitation",
        subject_id: invitation.id, kind: "invitation_submitted")
      assert_select "[data-owner-notification-id=?]", event.id.to_s, count: 1
      get owner_activity_events_path(kind: "invitation_submitted")
      assert_response :success
      assert_select "a[href=?]", owner_invitation_path(invitation), minimum: 1
      items = Calendar::OwnerActivity.between(workspace: @workspace,
        from: invitation.created_at.beginning_of_day, through: Time.current.end_of_day + 1.second)
      assert_equal 1, items.count { |item| item[:subject_id] == invitation.id &&
        item[:subject_type] == "ClientRequestInvitation" && item[:status] == "invitation_submitted" }
      get export_owner_artifact_path(kind: "invitation", id: invitation.id)
      assert_equal intake.id, JSON.parse(response.body).dig("content", "linked_intake_id")
      get project_intake_path(intake)
      assert_response :success
      assert_select "[data-submitted-contextual-decisions]", text: /Synthetic client revision/
      engineering = nil
      assert_no_difference ["IntakeRequirementSet.count", "IntakeSpecVersion.count", "AiSpendEntry.count", "DomainOutboxEvent.count"] do
        get owner_requirements_path(intake, format: :json)
        assert_response :success
        assert_includes response.headers.fetch("Cache-Control"), "no-store"
        engineering = JSON.parse(response.body)
        assert_equal "contextual_engineering_v1", engineering.fetch("version")
        assert_equal receipt_digest, engineering.fetch("receipt_digest")
        assert_equal "private_draft", engineering.fetch("state")
        assert_equal "unsaved", engineering.fetch("source_state")
        assert_nil engineering.fetch("saved_requirement_id")
        assert_nil engineering.fetch("saved_requirement_version")
        refute engineering.fetch("approval_ready")
        assert_equal "Synthetic client revision", engineering.fetch("requirements").first.fetch("client_note")
        assert_equal "R-1", engineering.fetch("artifacts").first.fetch("source_refs").first.fetch("requirement_id")
        refute_includes response.body, @seed
        refute_includes response.body, row.owner_digest
      end
      get owner_requirements_path(intake)
      assert_response :success
      assert_select "input[name=receipt_digest][value=?]", receipt_digest, count: 1
      assert_no_difference ["IntakeRequirementSet.count", "DomainOutboxEvent.count"] do
        post owner_requirements_path(intake, format: :json), params: { receipt_digest: "0" * 64 }
        assert_response :conflict
      end
      assert_difference ["IntakeRequirementSet.count", "DomainOutboxEvent.count"], 1 do
        post owner_requirements_path(intake, format: :json), params: { receipt_digest: receipt_digest }
        assert_response :success
      end
      saved = intake.latest_requirement_set
      assert_equal invitation.id, saved.client_request_invitation_id
      assert_nil saved.intake_scope_revision_id
      assert_equal receipt_digest, saved.receipt_digest
      assert saved.contextual_source_current?
      assert_equal "delegate", saved.requirements.first.fetch("client_decision")
      assert saved.readonly?
      assert_raises(ActiveRecord::StatementInvalid) do
        IntakeRequirementSet.transaction(requires_new: true) do
          IntakeRequirementSet.where(id: saved.id).update_all(receipt_digest: nil)
        end
      end
      assert_equal receipt_digest, saved.reload.receipt_digest
      require Rails.root.join("db/migrate/20261206120000_add_contextual_source_to_intake_requirement_sets").to_s
      assert_raises(ActiveRecord::IrreversibleMigration) do
        AddContextualSourceToIntakeRequirementSets.new.migrate(:down)
      end
      assert_equal receipt_digest, saved.reload.receipt_digest
      dry_run = DomainOutbox::RequirementSetBackfillDryRun.preview(owner: @owner)
      assert_operator dry_run.fetch(:already_indexed), :>=, 1
      assert_equal 0, dry_run.fetch(:ineligible_sources)
      forged = intake.intake_requirement_sets.new(version: saved.version + 1, client_request_invitation: invitation,
        receipt_digest: receipt_digest, requirements: saved.requirements.map { |r| r.merge("status" => "suggested") })
      refute forged.valid?
      assert_no_difference ["IntakeRequirementSet.count", "DomainOutboxEvent.count"] do
        post owner_requirements_path(intake, format: :json), params: { receipt_digest: receipt_digest }
        assert_response :success
        assert_equal saved.id, JSON.parse(response.body).fetch("id")
        patch owner_requirements_path(intake), params: { base_version: saved.version, edits: {} }
        assert_response :conflict
      end
      get owner_requirements_path(intake)
      assert_response :success
      assert_select "input[name=receipt_digest]", count: 0
      get owner_requirements_path(intake, format: :json)
      persisted_engineering = JSON.parse(response.body)
      assert_equal saved.version, persisted_engineering.fetch("saved_requirement_version")
      assert_equal saved.id, persisted_engineering.fetch("saved_requirement_id")
      assert_equal "saved", persisted_engineering.fetch("source_state")
      assert_equal saved.requirements, persisted_engineering.fetch("requirements")
      assert_equal engineering.fetch("artifacts"), persisted_engineering.fetch("artifacts")
      assert_raises(ActiveRecord::RecordNotFound) do
        Intake::ContextualEngineeringDraft.from_saved_set(intake: intake, owner: @owner_b,
          set_id: saved.id, version: saved.version)
      end
      assert_raises(ActiveRecord::RecordNotFound) do
        Intake::ContextualEngineeringDraft.from_saved_set(intake: intake, owner: @owner,
          set_id: saved.id, version: saved.version + 1)
      end
      # Deliberate disposable-fixture corruption; the immutable model does not
      # permit ordinary edits. A stale set cannot be used as engineering source.
      IntakeRequirementSet.where(id: saved.id).update_all(receipt_digest: "f" * 64)
      assert_raises(Intake::ContextualDiscovery::Stale) do
        Intake::ContextualEngineeringDraft.from_saved_set(intake: intake, owner: @owner,
          set_id: saved.id, version: saved.version)
      end
      get owner_requirements_path(intake, format: :json)
      assert_response :success
      stale_engineering = JSON.parse(response.body)
      assert_equal "stale", stale_engineering.fetch("source_state")
      assert_nil stale_engineering.fetch("saved_requirement_version")
      get export_owner_artifact_path(kind: "requirements", id: saved.id)
      assert_response :conflict
      IntakeRequirementSet.where(id: saved.id).update_all(receipt_digest: receipt_digest)
      saved.reload
      get export_owner_artifact_path(kind: "requirements", id: saved.id)
      assert_response :success
      assert_equal saved.requirements, JSON.parse(response.body).fetch("content")
      review_params = { receipt_digest: receipt_digest, base_version: saved.version,
        review: { requirement_id: "R-1", disposition: "needs_clarification", note: "Synthetic technical question" } }
      assert_no_difference ["IntakeRequirementSet.count", "DomainOutboxEvent.count"] do
        patch owner_requirements_path(intake, format: :json), params: review_params.deep_merge(
          review: { disposition: "ready_for_technical_review" })
        assert_response :unprocessable_entity
        patch owner_requirements_path(intake, format: :json), params: review_params.deep_merge(
          review: { statement: "Unauthorized client rewrite" })
        assert_response :unprocessable_entity
      end
      assert_difference ["IntakeRequirementSet.count", "DomainOutboxEvent.count"], 1 do
        patch owner_requirements_path(intake, format: :json), params: review_params
        assert_response :success
      end
      reviewed = intake.latest_requirement_set
      assert_equal saved.version + 1, reviewed.version
      assert reviewed.contextual_source_current?
      assert_equal saved.requirements.first, reviewed.requirements.first.except("owner_review")
      assert_equal "owner", reviewed.requirements.first.dig("owner_review", "author_role")
      assert_equal @owner.id, reviewed.requirements.first.dig("owner_review", "author_user_id")
      assert_equal reviewed.version, reviewed.requirements.first.dig("owner_review", "requirement_version")
      assert_nil saved.reload.requirements.first["owner_review"]
      assert_equal ["owner_review"], Intake::RequirementRevisionDiff.new(previous: saved, current: reviewed).changes.first.fetch(:fields)
      assert_no_difference ["IntakeRequirementSet.count", "DomainOutboxEvent.count"] do
        patch owner_requirements_path(intake, format: :json), params: review_params
        assert_response :success
        assert_equal reviewed.id, JSON.parse(response.body).fetch("id")
        patch owner_requirements_path(intake, format: :json), params: review_params.deep_merge(review: { note: "Stale edit" })
        assert_response :conflict
        post owner_requirements_path(intake, format: :json), params: { receipt_digest: receipt_digest }
        assert_response :success
        assert_equal reviewed.id, JSON.parse(response.body).fetch("id")
      end
      assert_raises(Intake::ContextualDiscovery::Stale) do
        Intake::ContextualEngineeringDraft.from_saved_set(intake: intake, owner: @owner,
          set_id: saved.id, version: saved.version)
      end
      get owner_requirements_path(intake, format: :json)
      assert_response :success
      current_engineering = JSON.parse(response.body)
      assert_equal reviewed.version, current_engineering.fetch("saved_requirement_version")
      assert_equal ["owner_review"], current_engineering.fetch("requirement_history").first.fetch("changes").first.fetch("fields")
      assert_equal "stale", Intake::ContextualEngineeringDraft.changes(
        previous: persisted_engineering, current: current_engineering).fetch("requirements")
      get owner_requirements_path(intake, requirement_id: "R-1")
      assert_response :success
      assert_select "[data-owner-review-client-source]", text: /Synthetic client revision/
      assert_select "[data-owner-review-saved]", text: /Synthetic technical question/
      assert_select "#contextual-owner-review-form input[name='base_version'][value=?]", reviewed.version.to_s
      assert_select "#owner_review_needs_clarification[checked]"
      assert_select "#owner_review_ready_for_technical_review", count: 0
      assert_select "[data-owner-review-history-version=?] [data-owner-review-change='R-1']", reviewed.version.to_s
      assert_no_difference ["IntakeRequirementSet.count", "DomainOutboxEvent.count"] do
        patch owner_requirements_path(intake), params: review_params
        assert_response :see_other
        patch owner_requirements_path(intake), params: review_params.deep_merge(review: { note: "Pending stale owner note" })
        assert_response :conflict
        assert_select "[data-owner-review-error]"
        assert_select "#owner_review_note", text: /Pending stale owner note/
        assert_select "[data-owner-review-saved]", text: /Synthetic technical question/
        assert_select "#contextual-owner-review-form[data-wa-invalid-draft='true']"
        patch owner_requirements_path(intake), params: review_params.merge(base_version: reviewed.version).deep_merge(
          review: { disposition: "ready_for_technical_review", note: "Invalid owner choice" })
        assert_response :unprocessable_entity
        assert_select "[data-owner-review-error]"
      end
      assert_difference ["IntakeRequirementSet.count", "DomainOutboxEvent.count"], 1 do
        patch owner_requirements_path(intake), params: review_params.merge(base_version: reviewed.version).deep_merge(
          review: { disposition: "review_required", note: "New owner note" })
        assert_response :see_other
      end
      follow_redirect!
      assert_response :success
      revised = intake.latest_requirement_set
      assert_equal reviewed.version + 1, revised.version
      assert_equal saved.requirements.first, revised.requirements.first.except("owner_review")
      assert_equal "New owner note", revised.requirements.first.dig("owner_review", "note")
      assert_equal "Synthetic technical question", reviewed.reload.requirements.first.dig("owner_review", "note")
      assert_select "[data-owner-review-saved]", text: /New owner note/
      assert_select "[data-owner-review-history-version=?] [data-owner-review-change='R-1']", revised.version.to_s
      assert_no_difference ["IntakeSpecVersion.count", "AiSpendEntry.count"] do
        post draft_spec_admin_project_intake_path(intake)
        assert_response :conflict
      end
      sign_out
      # A separate synthetic network participant, not a rate-limit bypass in app code.
      # Five logins on the default IP already exercised the normal limiter.
      post account_session_path, params: { email: @owner_b.email, password: PASSWORD },
        env: { "REMOTE_ADDR" => "192.0.2.21" }
      assert_redirected_to workspace_path
      get project_intake_path(intake)
      assert_response :not_found
      get owner_invitation_path(invitation)
      assert_response :not_found
      get export_owner_artifact_path(kind: "invitation", id: invitation.id)
      assert_response :not_found
      get owner_requirements_path(intake, format: :json)
      assert_response :not_found
      post owner_requirements_path(intake, format: :json), params: { receipt_digest: receipt_digest }
      assert_response :not_found
      get export_owner_artifact_path(kind: "requirements", id: saved.id)
      assert_response :not_found
      patch owner_requirements_path(intake, format: :json), params: review_params
      assert_response :not_found
      get owner_requirements_path(intake, requirement_id: "R-1")
      assert_response :not_found
      patch owner_requirements_path(intake), params: review_params
      assert_response :not_found
    end
  end

  private

  def proposal
    { seed_title: "Fictional Rails form change", seed_project_type: "rails_bugfix", seed_goal: @seed }
  end

  def issue_invitation
    post owner_invitations_path, params: {
      proposal: proposal.merge(
        brief_selections: { tasks: %w[bugfix tests], backend: ["rails"] },
        brief_decisions: { deployment: "client" },
        brief_notes: "Synthetic test job"
      ),
      service_version_ids: [@offering.published_version_id]
    }
    assert_redirected_to owner_invitations_path
    follow_redirect!
    assert_response :success
    element = css_select("#e2-invite-link").first
    assert element, "one-time owner copyable link missing"
    url = element["value"]
    match = URI(url).fragment.to_s.match(/\Atoken=([0-9a-f]{64})\z/)
    assert match, "token should appear only in fragment"
    match[1]
  end

  def published_service(workspace, capability)
    offering = OwnerServices::Catalogue.new(workspace: workspace).create_draft!(
      service_fields(capability, title: "Fix a synthetic Rails form")
    )
    version = offering.latest_version
    version.update!(approved_at: Time.current)
    offering.update!(approved_version: version, published_version: version)
    offering
  end

  def login(user)
    post account_session_path, params: { email: user.email, password: PASSWORD }
    assert_response :redirect
    assert_redirected_to(user.role == "owner" ? workspace_path :
                         (ClientRequestInvitation.exists? && response.headers["Location"].include?("invite") ?
                           client_invitation_preview_path : client_home_path))
  end

  def sign_out
    delete sign_out_path
    assert_redirected_to root_path
  end
end
