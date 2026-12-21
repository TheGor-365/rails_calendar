# Destructive DDL rehearsal ONLY against the fresh, disposable PG18 CI DB.
# Never run against local review, staging, production or an externally supplied DB.
def check(condition, message)
  raise message unless condition
end

check(ENV["GITHUB_ACTIONS"] == "true" && Rails.env.test?, "CI-only rehearsal")
check(ENV["RC_LOCAL_TEST_DATABASE_URL"] == "postgresql://postgres:postgres@127.0.0.1:5432/ruby_calendar_pg18_compat",
  "Unexpected database URL")
check(ENV["DATABASE_URL"].blank? && ENV["RC_LOCAL_DEV_DATABASE_URL"].blank? &&
  ENV["XAI_API_KEY"].blank?, "Unexpected external environment")
db = ActiveRecord::Base.connection
check(db.select_value("SELECT current_database()") == "ruby_calendar_pg18_compat" &&
  db.select_value("SHOW server_version_num").to_i / 10_000 == 18 &&
  !db.transaction_open? && User.count.zero? && ProjectIntake.count.zero? &&
  IntakeRequirementSet.count.zero?, "Fresh PG18 database required")
require Rails.root.join("db/migrate/20261206120000_add_contextual_source_to_intake_requirement_sets").to_s
migration = AddContextualSourceToIntakeRequirementSets.new

ActiveRecord::Base.transaction do
  intake = ProjectIntake.create!(title: "Synthetic migration preservation", project_type: "rails_bugfix",
    goal: "Fictional booking form with a validation bug.", status: "interviewing", demo_consent_at: Time.current)
  scope = intake.intake_scope_revisions.create!(version: 1, author_role: "owner",
    answers: { "business_goal" => { "text" => "Repair fictional booking validation",
      "status" => "suggested", "responsibility" => "owner" } })
  rows = Intake::RequirementCandidates.new(scope_revision: scope).build
  set = intake.intake_requirement_sets.create!(version: 1, intake_scope_revision: scope, requirements: rows)
  sql = "SELECT id, project_intake_id, intake_scope_revision_id, version, requirements::text, created_at, updated_at FROM intake_requirement_sets WHERE id = #{set.id.to_i}"
  expected = db.select_one(sql)
  check(expected.present?, "Legacy fixture missing")

  migration.migrate(:down)
  check(db.select_one(sql) == expected, "Legacy revision changed during rollback")
  check(!db.column_exists?(:intake_requirement_sets, :receipt_digest), "Rollback left digest column")
  check(!db.column_exists?(:intake_requirement_sets, :client_request_invitation_id), "Rollback left invitation FK")
  check(!db.columns(:intake_requirement_sets).find { |col| col.name == "intake_scope_revision_id" }.null,
    "Rollback failed to restore legacy non-null FK")
  migration.migrate(:up)
  check(db.select_one(sql) == expected, "Legacy revision changed during re-upgrade")
  check(db.column_exists?(:intake_requirement_sets, :receipt_digest), "Digest column missing")
  check(db.column_exists?(:intake_requirement_sets, :client_request_invitation_id), "Invitation FK missing")
  check(db.check_constraints(:intake_requirement_sets).any? { |constraint| constraint.name == "chk_requirement_set_exact_source" },
    "Exact source constraint missing")
  check(db.select_value("SELECT COUNT(*) FROM intake_requirement_sets WHERE id = #{set.id.to_i} AND client_request_invitation_id IS NULL AND receipt_digest IS NULL").to_i == 1,
    "Legacy source discriminant changed")
  # Transaction rollback removes the synthetic fixture and reverts the rehearsal
  # DDL, preserving the already-applied Rails schema and migration version.
  raise ActiveRecord::Rollback
end

check(ProjectIntake.count.zero? && IntakeRequirementSet.count.zero?, "Synthetic fixture remained")
check(db.column_exists?(:intake_requirement_sets, :receipt_digest), "Final schema changed")
puts "PG18_CONTEXTUAL_REQUIREMENT_DOWN_UP_LEGACY_PRESERVATION_PASS"
