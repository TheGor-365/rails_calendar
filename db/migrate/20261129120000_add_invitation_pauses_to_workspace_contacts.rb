class AddInvitationPausesToWorkspaceContacts < ActiveRecord::Migration[8.1]
  def change
    add_column :workspace_contacts, :owner_invites_paused_at, :datetime
    add_column :workspace_contacts, :client_invites_paused_at, :datetime
  end
end
