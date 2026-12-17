require "digest"

module InvitationDraft
  # Internal transactional issuance for the local pilot. No HTTP action calls
  # this yet: the exact recipient/document consent UI and recipient view must
  # be implemented and reviewed before enabling delivery.
  class AddressedDelivery
    def self.call(owner:, draft:, recipient_id:, revision:, document_number:,
                  package_digest:, client_digest:, project_type:, delivery_key:, share_approved:, recipient_email_digest: nil)
      unless (Rails.env.development? || Rails.env.test?) &&
             ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] == "true" &&
             owner&.role == "owner" && draft.workspace.owner_user_id == owner.id &&
             share_approved == true && recipient_id.is_a?(Integer) && recipient_id.positive? &&
             revision.is_a?(Integer) && revision >= 0 &&
             document_number.is_a?(Integer) && document_number.positive? &&
             [package_digest, client_digest].all? { |digest| digest.is_a?(String) && digest.match?(/\A[0-9a-f]{64}\z/) } &&
             ProjectIntake::TYPES.include?(project_type) &&
             delivery_key.is_a?(String) && delivery_key.match?(/\A[0-9a-f]{32}\z/)
        raise InvitationDraftSession::Invalid, "Delivery approval required"
      end

      workspace = draft.workspace
      # Share the workspace lock with legacy issuance and contact pause/resume.
      # The draft lock serializes package edits and recovery checkpoints.
      workspace.with_lock do
        draft.with_lock do
          unless owner.reload.role == "owner" && workspace.owner_user_id == owner.id && draft.workspace_id == workspace.id
            raise InvitationDraftSession::Invalid, "Owner draft required"
          end
          recipient = User.lock.find_by(id: recipient_id, role: "client")
          raise InvitationDraftSession::Invalid, "Recipient unavailable" unless recipient&.verified_client?
          if recipient_email_digest && Digest::SHA256.hexdigest(recipient.email) != recipient_email_digest
            raise InvitationDraftSession::Conflict
          end

          existing = workspace.client_request_invitations.find_by(delivery_key: delivery_key)
          if existing
            row = existing.invitation_draft_revision
            unless existing.recipient_user_id == recipient.id && existing.seed_project_type == project_type &&
                   row && row.invitation_draft_session_id == draft.id && row.number == document_number &&
                   row.package_digest == package_digest && existing.approved_document_digest == client_digest &&
                   row.client_digest == client_digest
              raise InvitationDraftSession::Conflict
            end
            # A receipt replay is not a new send, even after a contact pause.
            next existing
          end

          if workspace.workspace_contacts.find_by(client_user_id: recipient.id)&.invitations_paused?
            raise InvitationDraftSession::Invalid, "Recipient unavailable"
          end

          # Profile edits/approvals use this row lock; publication changes use
          # the workspace lock (also held here). Approved source rows are immutable.
          profile = workspace.professional_profile
          raise InvitationDraftSession::Conflict unless profile
          profile.lock!
          preview = DeliveryPreview.call(owner: owner, draft: draft)
          unless preview.values_at(:draft_revision, :document_number, :package_digest, :client_digest) ==
                 [revision, document_number, package_digest, client_digest]
            raise InvitationDraftSession::Conflict
          end
          row = draft.invitation_draft_revisions.find_by!(number: document_number)
          if workspace.client_request_invitations.exists?(invitation_draft_revision_id: row.id,
              recipient_user_id: recipient.id)
            raise InvitationDraftSession::Conflict
          end

          # Never copy the owner task/notes or truncate the approved document
          # into the legacy goal. The recipient confirms their own short goal.
          workspace.client_request_invitations.create!(
            recipient_user: recipient, delivery_key: delivery_key,
            invitation_draft_revision: row, approved_document_digest: client_digest,
            document_approved_at: Time.current, seed_title: row.package.fetch("title"),
            seed_project_type: project_type,
            seed_goal: I18n.t("addressed_invitation.goal_pending", locale: row.locale),
            service_version_ids: [], expires_at: ClientRequestInvitation::TTL.from_now,
            token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32)))
        end
      end
    rescue ActiveRecord::RecordNotUnique
      raise InvitationDraftSession::Conflict
    end
  end
end
