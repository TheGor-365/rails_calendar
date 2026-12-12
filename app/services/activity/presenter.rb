module Activity
  # One allowlisted navigation map for calendar, library and activity history.
  # Never interpret an arbitrary database string as a URL.
  class Presenter
    ICONS = {
      "invitation_issued" => "send-check", "invitation_claimed" => "envelope-check",
      "invitation_submitted" => "envelope-check", "invitation_revoked" => "envelope-x",
      "invitation_draft_created" => "file-earmark-text", "invitation_draft_selection_saved" => "file-earmark-text",
      "intake_created" => "clipboard2-check", "requirements_saved" => "list-check",
      "scope_revision_saved" => "journal-text", "profile_discovery_saved" => "person-badge",
      "ai_attempted" => "stars", "ai_settled" => "stars",
      "ai_uncertain" => "exclamation-circle", "ai_cancelled" => "x-circle",
      "conversation_created" => "chat-dots",
      "ai_reply_saved" => "chat-left-text",
      "service_published" => "briefcase",
      "service_unpublished" => "briefcase-fill"
    }.freeze

    def self.display(event, saved_task_title: false)
      paths = Rails.application.routes.url_helpers
      title = event.title
      path = case event.subject_type
      when "InvitationDraftSession"
        draft = InvitationDraftSession.where(workspace_id: event.workspace_id).find_by(id: event.subject_id)
        if draft && ActivityEvent::DRAFT_KINDS.include?(event.kind)
          title = "##{draft.id} · #{draft.display_title}" if saved_task_title
          paths.owner_invitation_composer_path(draft_id: draft.id)
        else
          paths.owner_artifacts_path
        end
      when "ClientRequestInvitation" then paths.owner_invitation_path(event.subject_id)
      when "ProjectIntake" then paths.project_intake_path(event.subject_id)
      when "ProfessionalDiscoveryRevision"
        revision = ProfessionalDiscoveryRevision.joins(:professional_profile)
          .where(professional_profiles: { workspace_id: event.workspace_id })
          .find_by(id: event.subject_id)
        if revision && event.kind == "profile_discovery_saved" &&
            revision.author_id == revision.professional_profile.workspace.owner_user_id
          title = I18n.t("activity_journal.discovery_revision", version: revision.version)
          paths.owner_practice_path(workflow: "profile_discovery", revision_id: revision.id)
        else
          paths.owner_practice_path
        end
      when "IntakeScopeRevision"
        source = IntakeScopeRevision.joins(:project_intake)
          .where(project_intakes: { workspace_id: event.workspace_id })
          .find_by(id: event.subject_id)
        source ? paths.owner_requirements_path(source.project_intake_id) :
          paths.owner_artifacts_path
      when "IntakeRequirementSet"
        source = IntakeRequirementSet.joins(:project_intake)
          .where(project_intakes: { workspace_id: event.workspace_id })
          .find_by(id: event.subject_id)
        source ? paths.owner_requirements_path(source.project_intake_id) : paths.owner_artifacts_path
      when "AiSpendEntry"
        entry = AiSpendEntry.find_by(id: event.subject_id) if event.kind == "ai_settled"
        Activity::SourceLinks.ai_conversation_path(
          workspace_id: event.workspace_id, spend_entry: entry
        ) || paths.owner_ai_activity_path
      when "OwnerAiConversation"
        conversation = OwnerAiConversation.where(workspace_id: event.workspace_id)
          .find_by(id: event.subject_id)
        conversation && !conversation.removed? ?
          paths.owner_ai_conversation_path(conversation) : paths.owner_ai_conversations_path
      when "ServiceOfferingPublication"
        publication = ServiceOfferingPublication.joins(:service_offering)
          .where(service_offerings: { workspace_id: event.workspace_id })
          .find_by(id: event.subject_id)
        publication ? paths.owner_service_path(publication.service_offering_id) :
          paths.owner_artifacts_path
      when "OwnerAiMessage"
        reply = OwnerAiMessage.joins(:owner_ai_conversation)
          .where(owner_ai_conversations: { workspace_id: event.workspace_id })
          .find_by(id: event.subject_id, role: "assistant", state: "settled")
        conversation = reply&.owner_ai_conversation
        if conversation && !conversation.removed? && reply.ai_spend_entry&.status == "settled"
          paths.owner_ai_conversation_path(conversation)
        else
          paths.owner_ai_conversations_path
        end
      else paths.owner_artifacts_path
      end
      { kind: ActivityEvent::DRAFT_KINDS.include?(event.kind) ? :invitation_draft :
          event.kind.start_with?("ai_") ? :ai : event.kind.start_with?("invitation_") ? :invitation :
          event.kind.in?(%w[requirements_saved scope_revision_saved]) ? :requirements :
          event.kind == "conversation_created" ? :conversation :
          event.kind.start_with?("service_") ? :service : :request,
        icon: ICONS.fetch(event.kind, "activity"), title: title,
        created_at: event.occurred_at, path: path, status: event.kind,
        subject_type: event.subject_type, subject_id: event.subject_id }
    end
  end
end
