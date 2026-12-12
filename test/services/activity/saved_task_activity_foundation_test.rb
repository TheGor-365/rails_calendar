require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class SavedTaskActivityFoundationTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData

  setup do
    @owner = make_test_owner("saved-task-foundation-#{SecureRandom.hex(6)}@example.test")
    @other = make_test_owner("saved-task-other-#{SecureRandom.hex(6)}@example.test")
    @workspace = @owner.create_owner_workspace!
    @foreign = @other.create_owner_workspace!
  end

  def create_draft
    @workspace.invitation_draft_sessions.create!(
      creation_key: SecureRandom.hex(16), title: "Synthetic private title",
      goal: "Synthetic private goal must not be copied", locale: "en",
      selection_seed: { "version" => "selection_v2" })
  end

  test "creation and meaningful selection revision use stable immutable keys and default deny" do
    draft = nil
    created = nil
    assert_difference("ActivityEvent.count", 2) do
      InvitationDraftSession.transaction(requires_new: true) do
        draft = create_draft
        created = Activity::Recorder.record_saved_task!(workspace: @workspace, draft: draft, action: :created)
        assert_equal created.id, Activity::Recorder.record_saved_task!(workspace: @workspace, draft: draft, action: :created).id
        assert_equal draft.created_at, created.occurred_at
        draft.update!(goal: "Synthetic changed private goal")
        edited = Activity::Recorder.record_saved_task!(workspace: @workspace, draft: draft, action: :selection_saved)
        assert_equal edited.id, Activity::Recorder.record_saved_task!(workspace: @workspace, draft: draft, action: :selection_saved).id
        assert_equal({ "version" => draft.lock_version }, edited.metadata)
        assert_equal draft.updated_at, edited.occurred_at
        assert_equal "InvitationDraftSession:#{draft.id}:invitation_draft_selection_saved:v#{draft.lock_version}", edited.event_key
        assert_equal "##{draft.id}", edited.title
        refute_includes edited.attributes.to_json, "Synthetic"
      end
    end
    assert_equal "InvitationDraftSession:#{draft.id}:invitation_draft_created", created.event_key
    assert_equal({}, created.metadata)
    assert_equal "##{draft.id}", created.title
    refute_includes created.attributes.to_json, "Synthetic"
    assert created.readonly?
    refute ActivityEvent.visible_for_owner.exists?(id: created.id)
    refute Activity::Inbox.unread_for(owner: @owner).exists?(id: created.id)
    assert_raises(ActiveRecord::RecordNotFound) { Activity::Inbox.mark_read!(owner: @owner, event: created) }
    assert_raises(ActiveRecord::RecordNotFound) { Activity::Inbox.mark_read!(owner: @other, event: created) }
    assert_no_difference("ActivityEventRead.count") { Activity::Inbox.mark_all_read!(owner: @owner) }
  end

  test "foreign workspace no-op and legacy recorder cannot record a saved-task event" do
    draft = create_draft
    assert_no_difference("ActivityEvent.count") do
      assert_raises(ArgumentError) do
        Activity::Recorder.record_saved_task!(workspace: @foreign, draft: draft, action: :created)
      end
      draft.reload
      assert_raises(ArgumentError) do
        Activity::Recorder.record_saved_task!(workspace: @workspace, draft: draft, action: :selection_saved)
      end
      draft.update!(state: "generating")
      assert_raises(ArgumentError) do
        Activity::Recorder.record_saved_task!(workspace: @workspace, draft: draft, action: :selection_saved)
      end
      assert_nil Activity::Recorder.record!(workspace: @workspace, subject: draft,
        kind: "invitation_draft_created", title: "untrusted")
    end
  end

  test "canonical creation and its event roll back together" do
    assert_no_difference(["InvitationDraftSession.count", "ActivityEvent.count"]) do
      InvitationDraftSession.transaction(requires_new: true) do
        draft = create_draft
        Activity::Recorder.record_saved_task!(workspace: @workspace, draft: draft, action: :created)
        raise ActiveRecord::Rollback
      end
    end
  end
end
