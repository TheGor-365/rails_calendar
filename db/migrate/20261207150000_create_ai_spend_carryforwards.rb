class CreateAiSpendCarryforwards < ActiveRecord::Migration[8.1]
  def up
    create_table :ai_spend_carryforwards do |t|
      t.string :request_digest, limit: 64, null: false
      t.string :subject_kind, limit: 16, null: false
      t.references :owner_user, foreign_key: { to_table: :users }
      t.bigint :charged_ticks, null: false
      t.datetime :occurred_at, null: false
      t.datetime :created_at, null: false
    end
    add_index :ai_spend_carryforwards, :request_digest, unique: true
    add_index :ai_spend_carryforwards, :occurred_at
    add_check_constraint :ai_spend_carryforwards,
      "request_digest ~ '^[0-9a-f]{64}$' AND charged_ticks BETWEEN 0 AND 1000000000000",
      name: "chk_ai_carryforward_amount"
    add_check_constraint :ai_spend_carryforwards,
      "(subject_kind = 'profile' AND owner_user_id IS NOT NULL) OR (subject_kind = 'retired_intake' AND owner_user_id IS NULL)",
      name: "chk_ai_carryforward_subject"
  end

  def down
    if select_value("SELECT 1 FROM ai_spend_carryforwards LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "Preserve imported financial history before restoring a reviewed backup"
    end
    drop_table :ai_spend_carryforwards
  end
end
