class AddContextualSourceToIntakeRequirementSets < ActiveRecord::Migration[8.1]
  def up
    add_reference :intake_requirement_sets, :client_request_invitation, foreign_key: true,
      index: { name: "idx_requirement_sets_invitation" }
    add_column :intake_requirement_sets, :receipt_digest, :string, limit: 64
    change_column_null :intake_requirement_sets, :intake_scope_revision_id, true
    add_check_constraint :intake_requirement_sets,
      "(intake_scope_revision_id IS NOT NULL AND client_request_invitation_id IS NULL AND receipt_digest IS NULL) OR " \
      "(intake_scope_revision_id IS NULL AND client_request_invitation_id IS NOT NULL AND receipt_digest IS NOT NULL AND receipt_digest ~ '^[0-9a-f]{64}$')",
      name: "chk_requirement_set_exact_source"
  end

  def down
    # Never delete or flatten typed records to make a rollback succeed.
    if select_value("SELECT 1 FROM intake_requirement_sets WHERE client_request_invitation_id IS NOT NULL LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "Contextual requirement revisions exist; preserve them and restore a reviewed backup"
    end
    remove_check_constraint :intake_requirement_sets, name: "chk_requirement_set_exact_source"
    change_column_null :intake_requirement_sets, :intake_scope_revision_id, false
    remove_column :intake_requirement_sets, :receipt_digest
    remove_reference :intake_requirement_sets, :client_request_invitation, foreign_key: true,
      index: { name: "idx_requirement_sets_invitation" }
  end
end
