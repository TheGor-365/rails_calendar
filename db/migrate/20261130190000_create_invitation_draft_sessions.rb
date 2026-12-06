class CreateInvitationDraftSessions < ActiveRecord::Migration[8.1]
  def change
    create_table :invitation_draft_sessions do |t|
      t.references :workspace, null: false, foreign_key: true
      t.references :discovery_entry, foreign_key: { to_table: :ai_spend_entries }
      t.string :creation_key, null: false, limit: 32
      t.string :title, null: false, limit: 120
      t.text :goal, null: false
      t.string :locale, null: false, limit: 2
      t.string :state, null: false, default: "draft", limit: 16
      t.jsonb :questions, null: false, default: []
      t.jsonb :answers, null: false, default: {}
      t.datetime :authorized_at
      t.integer :lock_version, null: false, default: 0
      t.timestamps
    end
    add_index :invitation_draft_sessions, [:workspace_id, :creation_key], unique: true,
      name: "idx_invitation_drafts_workspace_key"
    add_check_constraint :invitation_draft_sessions,
      "state IN ('draft','generating','questions','ready','failed')",
      name: "chk_invitation_draft_state"
  end
end
