class AddCompositionRequestToInvitationDraftSessions < ActiveRecord::Migration[8.1]
  def change
    add_column :invitation_draft_sessions, :composition_request, :jsonb, null: false, default: {}
  end
end
