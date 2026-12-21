require "digest"
require "securerandom"

module InvitationDraft
  # Exact owner review only. A token is not consent, and preparing one
  # never creates an invitation, contact, intake, provider call or receipt.
  class DeliveryReview
    PURPOSE = "invitation-addressed-review-v1"

    def self.prepare(owner:, draft:, recipient_email:, project_type:)
      unless owner&.role == "owner" && draft.workspace.owner_user_id == owner.id &&
             recipient_email.is_a?(String) && recipient_email.bytesize <= 254 &&
             ProjectIntake::TYPES.include?(project_type)
        raise InvitationDraftSession::Invalid, "Invalid review"
      end
      email = recipient_email.strip.downcase
      raise InvitationDraftSession::Invalid, "Invalid review" unless email.match?(URI::MailTo::EMAIL_REGEXP)
      recipient = User.find_by(email: email, role: "client")
      unless recipient&.verified_client? &&
             !draft.workspace.workspace_contacts.find_by(client_user_id: recipient.id)&.invitations_paused?
        raise InvitationDraftSession::Invalid, "Recipient unavailable"
      end

      preview = DeliveryPreview.call(owner: owner, draft: draft)
      token = verifier.generate({
        "owner_id" => owner.id, "draft_id" => draft.id, "recipient_id" => recipient.id,
        "recipient_email_digest" => Digest::SHA256.hexdigest(recipient.email),
        "revision" => preview.fetch(:draft_revision), "document_number" => preview.fetch(:document_number),
        "package_digest" => preview.fetch(:package_digest), "client_digest" => preview.fetch(:client_digest),
        "project_type" => project_type, "delivery_key" => SecureRandom.hex(16)
      }, purpose: PURPOSE, expires_in: 15.minutes)
      preview.merge(recipient_email: recipient.email, project_type: project_type, review_token: token)
    end

    # For the forthcoming consent POST. Not exposed as a controller action.
    def self.deliver!(owner:, draft:, review_token:, share_approved:)
      unless share_approved == true && review_token.is_a?(String) && review_token.bytesize <= 8192
        raise InvitationDraftSession::Invalid, "Explicit approval required"
      end
      payload = verifier.verified(review_token, purpose: PURPOSE)
      unless payload.is_a?(Hash) && payload["owner_id"] == owner&.id && payload["draft_id"] == draft.id
        raise InvitationDraftSession::Invalid, "Review expired or invalid"
      end
      AddressedDelivery.call(owner: owner, draft: draft, share_approved: true,
        recipient_id: payload.fetch("recipient_id"), recipient_email_digest: payload.fetch("recipient_email_digest"),
        revision: payload.fetch("revision"), document_number: payload.fetch("document_number"),
        package_digest: payload.fetch("package_digest"), client_digest: payload.fetch("client_digest"),
        project_type: payload.fetch("project_type"), delivery_key: payload.fetch("delivery_key"))
    rescue KeyError
      raise InvitationDraftSession::Invalid, "Review expired or invalid"
    end

    def self.verifier
      Rails.application.message_verifier("invitation-addressed-review-v1")
    end
    private_class_method :verifier
  end
end
