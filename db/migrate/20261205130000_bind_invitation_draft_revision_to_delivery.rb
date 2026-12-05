class BindInvitationDraftRevisionToDelivery < ActiveRecord::Migration[8.1]
  def change
    add_reference :client_request_invitations, :invitation_draft_revision,
      null: true, foreign_key: true, index: { name: "idx_client_invite_draft_revision" }
    add_column :client_request_invitations, :approved_document_digest, :string, limit: 64
    add_column :client_request_invitations, :document_approved_at, :datetime

    add_index :client_request_invitations, [:invitation_draft_revision_id, :recipient_user_id],
      unique: true, where: "invitation_draft_revision_id IS NOT NULL",
      name: "idx_client_invite_revision_recipient"

    add_check_constraint :client_request_invitations,
      "(invitation_draft_revision_id IS NULL AND approved_document_digest IS NULL AND document_approved_at IS NULL) OR " \
      "(invitation_draft_revision_id IS NOT NULL AND recipient_user_id IS NOT NULL AND delivery_key IS NOT NULL " \
      "AND approved_document_digest IS NOT NULL AND approved_document_digest ~ '^[0-9a-f]{64}$' " \
      "AND document_approved_at IS NOT NULL AND reissued_from_invitation_id IS NULL " \
      "AND owner_ai_entry_id IS NULL AND approved_client_preview IS NULL)",
      name: "chk_client_invite_document_binding"
  end
end
