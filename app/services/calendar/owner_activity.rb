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
        drafts = workspace.invitation_draft_sessions
        drafts.where(created_at: from...through).each do |draft|
          items << draft_item(draft, :created, draft.created_at)
        end
        drafts.where(updated_at: from...through).where("updated_at > created_at").each do |draft|
          items << draft_item(draft, :updated, draft.updated_at)
        end
      end
      items.sort_by { |item| [item[:created_at], item[:title]] }.reverse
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
