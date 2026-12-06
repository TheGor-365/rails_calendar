class CreateInvitationDraftNoteRevisions < ActiveRecord::Migration[8.1]
  def up
    create_table :invitation_draft_note_revisions do |t|
      t.references :invitation_draft_revision, null: false, foreign_key: true, index: false
      t.references :author, null: false, foreign_key: { to_table: :users }, index: true
      t.string :requirement_id, null: false, limit: 40
      t.integer :version, null: false
      t.text :note, null: false
      t.datetime :created_at, null: false
    end
    add_index :invitation_draft_note_revisions,
      [:invitation_draft_revision_id, :author_id, :requirement_id, :version],
      unique: true, name: "idx_inv_note_revision_lineage"
    add_check_constraint :invitation_draft_note_revisions,
      "version > 0 AND requirement_id ~ '^R-[0-9]+$' AND char_length(note) <= 200",
      name: "chk_inv_note_revision_payload"
  end

  def down
    if select_value("SELECT 1 FROM invitation_draft_note_revisions LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "Private note history exists; preserve it before restoring a reviewed backup"
    end
    drop_table :invitation_draft_note_revisions
  end
end
