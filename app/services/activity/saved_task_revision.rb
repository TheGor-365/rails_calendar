module Activity
  # Opaque change detector for the canonical saved-task ledger. Call only
  # after the owner/workspace/local pilot request policy has been checked.
  # One aggregate query, no draft content or browser-stored data.
  class SavedTaskRevision
    def self.for(workspace:)
      scope = ActivityEvent.visible_for_owner(include_saved_tasks: true)
        .where(workspace_id: workspace.id, subject_type: ActivityEvent::DRAFT_SUBJECT_TYPE,
          kind: ActivityEvent::DRAFT_KINDS)
      count, latest = scope.pick(Arel.sql("COUNT(*)"), Arel.sql("MAX(activity_events.id)"))
      Digest::SHA256.hexdigest([workspace.id, count, latest].to_json)
    end
  end
end
