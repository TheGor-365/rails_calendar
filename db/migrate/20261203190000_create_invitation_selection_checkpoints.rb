class CreateInvitationSelectionCheckpoints < ActiveRecord::Migration[8.1]
  def change
    create_table :invitation_selection_checkpoints do |t|
      t.references :invitation_draft_session, null: false, index: { unique: true },
        foreign_key: { on_delete: :cascade }
      t.integer :base_revision, null: false
      t.string :version, limit: 32, null: false
      t.string :catalog_digest, limit: 64, null: false
      t.string :locale, limit: 2, null: false
      t.jsonb :selection_payload, null: false
      t.timestamps
    end
    add_check_constraint :invitation_selection_checkpoints, "base_revision >= 0",
      name: "chk_inv_selection_checkpoint_revision"
    add_check_constraint :invitation_selection_checkpoints,
      "jsonb_typeof(selection_payload) = 'object' AND octet_length(selection_payload::text) <= 16000",
      name: "chk_inv_selection_checkpoint_payload"
  end
end
