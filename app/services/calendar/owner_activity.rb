require "set"

# Private, read-only projection of persisted owner actions into calendar dates.
# Existing authoritative records are NOT copied or mutated here. Durable event
# outbox, notifications and cross-surface subscriptions are a separate phase.
module Calendar
  class OwnerActivity
    def self.between(workspace:, from:, through:, include_invitation_drafts: false)
      events = ActivityEvent.visible_for_owner.where(workspace_id: workspace.id, occurred_at: from...through)
        .order(occurred_at: :desc, id: :desc).limit(250).to_a
      items = events.map { |entry| Activity::Presenter.display(entry) }
      # Existing historical sources predate the event ledger. Show them only
      # if no event for that exact source has been captured.
      captured = events.map { |entry| [entry.subject_type, entry.subject_id] }.to_set
      workspace.client_request_invitations.where(created_at: from...through).each do |record|
        next if captured.include?(["ClientRequestInvitation", record.id])
        items << {
          kind: :invitation, icon: "send-check", title: record.seed_title,
          created_at: record.created_at, path: Rails.application.routes.url_helpers.owner_invitation_path(record),
          status: record.state.to_s
        }
      end

      project_ids = ProjectIntake.submitted_for_owner.where(workspace_id: workspace.id).select(:id)
      ProjectIntake.submitted_for_owner.where(workspace_id: workspace.id, created_at: from...through).each do |record|
        next if captured.include?(["ProjectIntake", record.id])
        items << {
          kind: :request, icon: "clipboard2-check", title: record.title,
          created_at: record.created_at, path: Rails.application.routes.url_helpers.project_intake_path(record),
          status: record.status.to_s
        }
      end

      profile_id = workspace.professional_profile&.id
      profile_entries = profile_id ? AiSpendEntry.where(professional_profile_id: profile_id, project_intake_id: nil) : AiSpendEntry.none
      intake_entries = AiSpendEntry.where(project_intake_id: project_ids, professional_profile_id: nil)
      profile_entries.or(intake_entries).where(created_at: from...through).each do |entry|
        next if captured.include?(["AiSpendEntry", entry.id])
        result = entry.result.is_a?(Hash) ? entry.result : {}
        items << {
          kind: :ai, icon: "stars", title: result["heading"].presence || entry.operation,
          created_at: entry.created_at,
          path: Rails.application.routes.url_helpers.owner_ai_activity_path,
          status: entry.status
        }
      end

      IntakeRequirementSet.joins(:project_intake)
        .where(project_intakes: { workspace_id: workspace.id })
        .where(project_intake_id: project_ids)
        .where(created_at: from...through)
        .includes(:project_intake).each do |record|
        next if captured.include?(["IntakeRequirementSet", record.id])
        items << {
          kind: :requirements, icon: "list-check",
          title: "#{record.project_intake.title} · v#{record.version}",
          created_at: record.created_at,
          path: Rails.application.routes.url_helpers.owner_requirements_path(record.project_intake_id),
          status: "revision"
        }
      end
      if include_invitation_drafts
        # Canonical timestamps only. Recovery checkpoints never participate.
        # This is a snapshot of creation and latest update, not a full edit log.
        items.concat(task_items(workspace: workspace, from: from, through: through))
      end
      items.sort_by { |item| [item[:created_at], item[:title]] }.reverse
    end

    # Caller must already enforce the local owner pilot. Both surfaces share
    # the same task timeline; durable saves replace only exactly matched
    # snapshots, never an unrelated update or an older saved revision.
    # Search remains a display-title search on the bounded journal slice.
    def self.task_items(workspace:, from: nil, through: nil, limit: nil)
      events = ActivityEvent.visible_for_owner(include_saved_tasks: true)
        .where(workspace_id: workspace.id, subject_type: ActivityEvent::DRAFT_SUBJECT_TYPE,
          kind: ActivityEvent::DRAFT_KINDS)
      events = events.where("occurred_at >= ?", from) if from
      events = events.where("occurred_at < ?", through) if through
      events = events.order(occurred_at: :desc, id: :desc).limit(limit || 250).to_a
      drafts = workspace.invitation_draft_sessions.where(id: events.map(&:subject_id)).index_by(&:id)
      durable = events.filter_map do |event|
        draft = drafts[event.subject_id]
        next unless draft
        Activity::Presenter.display(event).merge(
          title: "##{draft.id} · #{draft.display_title}", event_id: event.id)
      end
      items = durable + draft_items(workspace: workspace, from: from, through: through,
        limit: limit, exclude_recorded: true)
      items.sort_by! { |item| [item[:created_at], item[:subject_id], item[:status], item[:event_id] || 0] }.reverse!
      limit ? items.first(limit) : items
    end

    # Historical canonical timestamps, not an immutable edit log.
    def self.draft_items(workspace:, from: nil, through: nil, limit: nil, exclude_recorded: false)
      items = []
      { created: :created_at, updated: :updated_at }.each do |action, column|
        scope = workspace.invitation_draft_sessions
        scope = scope.where("updated_at > created_at") if action == :updated
        if exclude_recorded
          kind = action == :created ? "invitation_draft_created" : "invitation_draft_selection_saved"
          # Match against the full ledger, not merely the limited displayed
          # event slice. Column is from the fixed two-element map above.
          scope = scope.where(<<~SQL.squish, ActivityEvent::DRAFT_SUBJECT_TYPE, kind)
            NOT EXISTS (
              SELECT 1 FROM activity_events
              WHERE activity_events.workspace_id = invitation_draft_sessions.workspace_id
              AND activity_events.subject_type = ?
              AND activity_events.subject_id = invitation_draft_sessions.id
              AND activity_events.kind = ?
              AND activity_events.occurred_at = invitation_draft_sessions.#{column}
            )
          SQL
        end
        scope = scope.where(InvitationDraftSession.arel_table[column].gteq(from)) if from
        scope = scope.where(InvitationDraftSession.arel_table[column].lt(through)) if through
        scope = scope.order(column => :desc, id: :desc)
        scope = scope.limit(limit) if limit
        scope.each { |draft| items << draft_item(draft, action, draft.public_send(column)) }
      end
      items.sort_by! { |item| [item[:created_at], item[:subject_id], item[:status]] }.reverse!
      limit ? items.first(limit) : items
    end

    def self.draft_item(draft, action, at)
      {
        kind: :invitation_draft, icon: "file-earmark-text",
        title: "##{draft.id} · #{draft.display_title}",
        created_at: at, path: Rails.application.routes.url_helpers.owner_invitation_composer_path(draft_id: draft.id),
        status: "invitation_draft_#{action}",
        subject_type: "InvitationDraftSession", subject_id: draft.id,
        projection_key: "invitation-draft:#{draft.id}:#{action}"
      }
    end
  end
end
