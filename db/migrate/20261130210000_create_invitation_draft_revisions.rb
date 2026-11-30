class CreateInvitationDraftRevisions < ActiveRecord::Migration[8.1]
  def change
    create_table :invitation_draft_revisions do |t|
      t.references :invitation_draft_session, null: false, foreign_key: true, index: false
      t.references :professional_context_snapshot, null: false, foreign_key: true,
        index: { name: "idx_inv_draft_rev_snapshot" }
      t.integer :number, null: false
      t.string :locale, null: false, limit: 2
      t.string :protocol_version, null: false, limit: 40
      t.string :source_digest, null: false, limit: 64
      t.string :context_digest, null: false, limit: 64
      t.string :package_digest, null: false, limit: 64
      t.jsonb :package, null: false
      t.jsonb :allowed_evidence_ids, null: false, default: []
      t.text :client_document, null: false
      t.text :owner_document, null: false
      t.string :client_digest, null: false, limit: 64
      t.string :owner_digest, null: false, limit: 64
      t.datetime :created_at, null: false
    end
    add_index :invitation_draft_revisions, [:invitation_draft_session_id, :number],
      unique: true, name: "idx_inv_draft_rev_session_number"
    add_check_constraint :invitation_draft_revisions, "number > 0",
      name: "chk_inv_draft_rev_number"
    add_check_constraint :invitation_draft_revisions, "locale IN ('en','ru','es','hy')",
      name: "chk_inv_draft_rev_locale"
    add_check_constraint :invitation_draft_revisions,
      "length(client_document) > 0 AND length(owner_document) > 0",
      name: "chk_inv_draft_rev_pair"
  end
end
