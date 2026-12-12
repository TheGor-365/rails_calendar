require "digest"
require "json"

module OwnerAi
  # Server-side owner metadata only. This is NOT a provider payload or consent.
  # No arbitrary source types, client draft/identity, document bytes, prompts,
  # recovery checkpoints or credentials. Existing request policy must be checked
  # by the caller; the current owner/workspace is also rechecked here.
  class TaskContext
    VERSION = "owner_task_metadata_v1"
    MAX_RECEIPTS = 20

    def self.read(owner:, draft_id:)
      InvitationDraftSession.uncached do
        raise ActiveRecord::RecordNotFound unless owner&.id &&
          User.exists?(id: owner.id, role: "owner")
        workspace = Workspace.find_by!(owner_user_id: owner.id)
        draft = workspace.invitation_draft_sessions.find(draft_id)
        latest_number = draft.invitation_draft_revisions.maximum(:number)

        # Scope both sides of the immutable binding. Select only state metadata,
        # never load client intake records or owner/client document bodies.
        rows = workspace.client_request_invitations.joins(:invitation_draft_revision)
          .where(invitation_draft_revisions: { invitation_draft_session_id: draft.id })
          .select("client_request_invitations.id", "client_request_invitations.claimed_at",
            "client_request_invitations.submitted_at", "client_request_invitations.revoked_at",
            "client_request_invitations.expires_at", "invitation_draft_revisions.number AS document_number")
          .order(id: :desc).limit(MAX_RECEIPTS + 1).to_a

        data = {
          "version" => VERSION,
          "task_id" => draft.id,
          "task_revision" => draft.lock_version,
          "task_state" => draft.state,
          "latest_document_number" => latest_number,
          "receipts" => rows.first(MAX_RECEIPTS).map { |row|
            { "id" => row.id, "document_number" => row.document_number,
              "state" => row.state.to_s }
          },
          "more_receipts" => rows.length > MAX_RECEIPTS,
          "provider_sharing" => "not_authorized"
        }
        # A bounded metadata fingerprint, not a global workspace revision or
        # proof of document integrity. Re-read before use; future provider use
        # needs explicit purpose-specific consent and a separate stale check.
        data.merge("context_revision" => Digest::SHA256.hexdigest(JSON.generate(data)))
      end
    end
  end
end
