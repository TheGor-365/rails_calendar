class AddRecoveryToInvitationDraftSessions < ActiveRecord::Migration[8.1]
  def change
    add_column :invitation_draft_sessions, :pending_request_digest, :string, limit: 64
    add_column :invitation_draft_sessions, :discovery_round, :integer, null: false, default: 0
    add_check_constraint :invitation_draft_sessions, "discovery_round BETWEEN 0 AND 2",
      name: "chk_invitation_draft_discovery_round"
  end
end
