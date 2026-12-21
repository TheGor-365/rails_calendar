class CreateProfessionalDiscoveryRevisions < ActiveRecord::Migration[8.1]
  def up
    create_table :professional_discovery_revisions do |t|
      t.references :professional_profile, null: false, foreign_key: true, index: false
      t.references :author, null: false, foreign_key: { to_table: :users }
      t.integer :version, null: false
      t.string :source_digest, limit: 64, null: false
      t.string :digest, limit: 64, null: false
      t.jsonb :payload, null: false
      t.datetime :created_at, null: false
    end
    add_index :professional_discovery_revisions, [:professional_profile_id, :version],
      unique: true, name: "idx_professional_discovery_revision"
    add_check_constraint :professional_discovery_revisions,
      "version > 0 AND source_digest ~ '^[0-9a-f]{64}$' AND digest ~ '^[0-9a-f]{64}$' AND jsonb_typeof(payload) = 'object'",
      name: "chk_professional_discovery_revision"
  end

  def down
    if select_value("SELECT 1 FROM professional_discovery_revisions LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "Preserve private discovery history before restoring a reviewed backup"
    end
    drop_table :professional_discovery_revisions
  end
end
