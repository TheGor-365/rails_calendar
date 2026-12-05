module OwnerInvitations
  # Acquires the invitation row lock before binding the verified client.
  # Replaying by the same user returns the same intake; a different user is denied.
  class Claim
    def self.call(invitation:, client:)
      raise ArgumentError, "verified client required" unless client&.verified_client?

      result = nil
      invitation.with_lock do
        result = if invitation.addressed? && invitation.recipient_user_id != client.id
          :already_claimed
        elsif invitation.claimed_at.present?
          if invitation.claimed_by_user_id == client.id
            intake = invitation.project_intake
            invitation.approved_document_for_claimed_request!(client: client, intake: intake) if invitation.document_bound?
            intake
          else
            :already_claimed
          end
        elsif invitation.revoked_at.present?
          :revoked
        elsif invitation.expires_at <= Time.current
          :expired
        elsif !invitation.valid_published_versions?
          :services_changed
        else
          # A bound invitation must have an intact recipient-approved document
          # before a client can create a request, even via a direct POST.
          invitation.approved_document_for_recipient!(client) if invitation.document_bound?
          intake = client.client_project_intakes.create!(
            workspace: invitation.workspace,
            title: invitation.seed_title,
            project_type: invitation.seed_project_type,
            # Only owner-reviewed client-facing copy becomes the first client draft.
            # The original owner hypothesis remains unchanged in the invitation.
            goal: invitation.approved_client_preview.presence || (invitation.addressed? ? I18n.t("addressed_invitation.goal_pending") : invitation.seed_goal),
            demo_consent_at: Time.current,
            status: "interviewing"
          )
          invitation.published_versions.each do |version|
            intake.intake_service_selections.create!(service_offering_version: version)
          end
          intake.intake_brief_revisions.create!(
            version: 1, author_role: "owner",
            selections: invitation.addressed? ? {} : invitation.brief_selections,
            decisions: invitation.addressed? ? {} : invitation.brief_decisions,
            notes: invitation.addressed? ? nil : invitation.brief_notes
          )
          invitation.update!(
            claimed_at: Time.current,
            claimed_by_user: client,
            project_intake: intake
          )
          intake
        end
      end
      result
    rescue InvitationDraftRevision::IntegrityError
      :invalid
    end
  end
end
