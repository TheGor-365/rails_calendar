class AddInvitationDraftSessionBudget < ActiveRecord::Migration[8.1]
  def change
    add_column :invitation_draft_sessions, :ai_budget_ticks, :bigint
    add_column :invitation_draft_sessions, :ai_authorized_until, :datetime
    add_reference :ai_spend_entries, :invitation_draft_session, foreign_key: true,
      index: { name: "idx_ai_spend_invitation_draft" }
    add_check_constraint :invitation_draft_sessions,
      "ai_budget_ticks IS NULL OR ai_budget_ticks BETWEEN 1000000000 AND 5000000000",
      name: "chk_invitation_draft_budget"
  end
end
