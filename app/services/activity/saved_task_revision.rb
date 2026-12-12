module Activity
  # Opaque change detector for the existing local owner read projections.
  # The saved_tasks_revision wire name is retained for compatibility with
  # calendar, library, journal and embedded-frame consumers. AI4 addressed
  # transitions invalidate these same views; no new polling channel is needed.
  # Call only after the owner/workspace/local pilot request policy is checked.
  class SavedTaskRevision
    def self.for(workspace:)
      scope = ActivityEvent.visible_for_owner(include_saved_tasks: true)
        .where(workspace_id: workspace.id, subject_type: ActivityEvent::DRAFT_SUBJECT_TYPE,
          kind: ActivityEvent::DRAFT_KINDS)
      count, latest = scope.pick(Arel.sql("COUNT(*)"), Arel.sql("MAX(activity_events.id)"))

      # Only owner-visible canonical transitions. In particular, never use
      # invitation.updated_at, client_fact_reviews, intake.updated_at or private
      # answers here: a client editing an unsubmitted draft must not invalidate
      # the owner's projection. State counts are monotonic for legal transitions.
      bound = workspace.client_request_invitations.where.not(invitation_draft_revision_id: nil)
      transitions = bound.pick(Arel.sql("COUNT(*)"), Arel.sql("MAX(client_request_invitations.id)"),
        Arel.sql("COUNT(claimed_at)"), Arel.sql("COUNT(submitted_at)"), Arel.sql("COUNT(revoked_at)"))
      expired = bound.where(claimed_at: nil, submitted_at: nil, revoked_at: nil)
        .where("expires_at <= ?", Time.current).count
      # A canonical change can precede after-commit indexing. A later replay
      # must invalidate again when its authorized event actually appears.
      indexed = ActivityEvent.visible_for_owner.where(workspace_id: workspace.id,
        subject_type: "ClientRequestInvitation", subject_id: bound.select(:id),
        kind: DomainOutboxEvent::INVITATION_EVENT_FIELDS.keys)
        .pick(Arel.sql("COUNT(*)"), Arel.sql("MAX(activity_events.id)"))

      discovery = ActivityEvent.visible_for_owner.where(workspace_id: workspace.id,
        subject_type: "ProfessionalDiscoveryRevision", kind: "profile_discovery_saved")
        .pick(Arel.sql("COUNT(*)"), Arel.sql("MAX(activity_events.id)"))
      Digest::SHA256.hexdigest([workspace.id, count, latest, transitions, expired, indexed, discovery].to_json)
    end
  end
end
