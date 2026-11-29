class CreateWorkspaceContacts < ActiveRecord::Migration[8.1]
  def up
    create_table :workspace_contacts do |t|
      t.references :workspace, null: false, foreign_key: true
      t.references :client_user, null: false, foreign_key: { to_table: :users }
      t.timestamps
      t.index [:workspace_id, :client_user_id], unique: true, name: "idx_workspace_contacts_pair"
    end
    execute <<~SQL
      INSERT INTO workspace_contacts (workspace_id, client_user_id, created_at, updated_at)
      SELECT pairs.workspace_id, pairs.client_user_id, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
      FROM (
        SELECT workspace_id, recipient_user_id AS client_user_id FROM client_request_invitations
        UNION
        SELECT workspace_id, claimed_by_user_id FROM client_request_invitations
        UNION
        SELECT workspace_id, client_user_id FROM project_intakes
      ) pairs
      JOIN users ON users.id = pairs.client_user_id
      WHERE pairs.workspace_id IS NOT NULL AND users.role = 'client' AND users.email_verified_at IS NOT NULL
      ON CONFLICT (workspace_id, client_user_id) DO NOTHING
    SQL
  end

  def down
    drop_table :workspace_contacts
  end
end
