#!/usr/bin/env bash
# CI-only synthetic rehearsal. Never point this at a real database.
set -euo pipefail
test "$GITHUB_ACTIONS" = true
test "$RAILS_ENV" = test
test "$PGHOST" = 127.0.0.1
test "$PGPORT" = 5432
test "$PGUSER" = postgres
test "$PGDATABASE" = rc_r1b_pg18_test
test "$RC_LOCAL_TEST_DATABASE_URL" = postgresql://postgres:postgres@127.0.0.1:5432/rc_r1b_pg18_test
test -z "$(printenv DATABASE_URL || true)"
test -z "$(printenv RC_LOCAL_DEV_DATABASE_URL || true)"
test -z "$(printenv XAI_API_KEY || true)"
base="$(realpath "$1")"
candidate="$(realpath "$2")"
test "$(git -C "$base" rev-parse HEAD)" = c968094b0d084e89ca3d569313f9c7fcb99becb5
migration=db/migrate/20261114003000_create_owner_intelligence_foundation.rb
test "$(git -C "$candidate" hash-object "$candidate/$migration")" = 728d74dc15b5b9553921ff9a65707a04dd07fa2f
test ! -e "$base/$migration"
cd "$base"
sql() { psql -XAt -v ON_ERROR_STOP=1 -h 127.0.0.1 -p 5432 -U postgres -d rc_r1b_pg18_test "$@"; }
test "$(sql -c "SELECT current_database() = 'rc_r1b_pg18_test' AND current_setting('server_version_num')::int / 10000 = 18 AND to_regclass('public.users') IS NULL")" = t
bundle install
bin/rails db:migrate
bin/rails db:abort_if_pending_migrations
test "$(sql -c "SELECT count(*) FROM schema_migrations")" = 11
test "$(sql -c "SELECT count(*) FROM ai_spend_entries")" = 0
sql <<'SQL'
INSERT INTO users(email, password_digest, role, created_at, updated_at)
VALUES ('r1b-synthetic@example.test','no-valid-password','owner',NOW(),NOW());
INSERT INTO project_intakes(title,project_type,goal,status,demo_consent_at,created_at,updated_at)
VALUES ('R1B synthetic intake','website','A fictional existing request','interviewing',NOW(),NOW(),NOW());
INSERT INTO ai_spend_entries(project_intake_id,operation,model,request_digest,status,reserved_ticks,charged_ticks,result,usage,resolved_at,created_at,updated_at)
SELECT id,'synthetic_intake','synthetic_model',repeat('a',64),'settled',10000,1200,'{"synthetic":true}','{"cost_in_usd_ticks":1200}',NOW(),NOW(),NOW()
FROM project_intakes WHERE title='R1B synthetic intake';
INSERT INTO ai_spend_entries(project_intake_id,operation,model,request_digest,status,reserved_ticks,created_at,updated_at)
SELECT id,'synthetic_intake','synthetic_model',repeat('b',64),'uncertain',10000,NOW(),NOW()
FROM project_intakes WHERE title='R1B synthetic intake';
SQL
fingerprint() {
  sql -c "SELECT md5(COALESCE(string_agg(to_jsonb(u)::text, E'\n' ORDER BY id),'')) FROM users u;
          SELECT md5(COALESCE(string_agg(to_jsonb(p)::text, E'\n' ORDER BY id),'')) FROM project_intakes p;
          SELECT md5(COALESCE(string_agg((to_jsonb(e)-'professional_profile_id')::text, E'\n' ORDER BY id),'')) FROM ai_spend_entries e;"
}
before="$(fingerprint)"
cp "$candidate/$migration" "$base/$migration"
bin/rails db:migrate
bin/rails db:abort_if_pending_migrations
test "$(sql -c "SELECT count(*) FROM schema_migrations")" = 12
test "$(sql -c "SELECT count(*) FROM schema_migrations WHERE version='20261114003000'")" = 1
test "$before" = "$(fingerprint)"
test "$(sql -c "SELECT count(*) FROM ai_spend_entries WHERE professional_profile_id IS NULL")" = 2
test "$(sql -c "SELECT count(*) FROM pg_constraint WHERE conrelid='ai_spend_entries'::regclass AND conname IN ('chk_ai_spend_exactly_one_subject','chk_ai_spend_status','chk_ai_spend_ticks_nonnegative') AND convalidated")" = 3
echo R1B_EXISTING_LEDGER_AND_BUSINESS_ROWS_PRESERVED=PASS

# Probe the new subject invariant against both legal subjects and both invalid combinations.
sql <<'SQL'
INSERT INTO workspaces(owner_user_id,created_at,updated_at)
SELECT id,NOW(),NOW() FROM users WHERE email='r1b-synthetic@example.test';
INSERT INTO professional_profiles(workspace_id,created_at,updated_at)
SELECT id,NOW(),NOW() FROM workspaces;
INSERT INTO ai_spend_entries(professional_profile_id,operation,model,request_digest,status,reserved_ticks,created_at,updated_at)
SELECT id,'synthetic_owner','synthetic_model',repeat('c',64),'uncertain',20000,NOW(),NOW()
FROM professional_profiles;
DO $$
DECLARE actual_constraint text;
BEGIN
  BEGIN
    INSERT INTO ai_spend_entries(operation,model,request_digest,status,reserved_ticks,created_at,updated_at)
    VALUES ('synthetic','synthetic',repeat('d',64),'reserved',1,NOW(),NOW());
    RAISE EXCEPTION 'Missing-subject row was accepted';
  EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS actual_constraint = CONSTRAINT_NAME;
    IF actual_constraint <> 'chk_ai_spend_exactly_one_subject' THEN RAISE; END IF;
  END;
  BEGIN
    INSERT INTO ai_spend_entries(project_intake_id,professional_profile_id,operation,model,request_digest,status,reserved_ticks,created_at,updated_at)
    SELECT p.id,f.id,'synthetic','synthetic',repeat('e',64),'reserved',1,NOW(),NOW()
    FROM project_intakes p CROSS JOIN professional_profiles f;
    RAISE EXCEPTION 'Double-subject row was accepted';
  EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS actual_constraint = CONSTRAINT_NAME;
    IF actual_constraint <> 'chk_ai_spend_exactly_one_subject' THEN RAISE; END IF;
  END;
END $$;
SQL
echo R1B_EXACTLY_ONE_LEDGER_SUBJECT=PASS

# Keep the OLD application code and expanded schema, as for a code-only rollback.
# No Grok or real provider request; the synthetic owner row must not disappear
# from the existing global held budget. Old intake writes must still work.
bin/rails runner '
  intake = ProjectIntake.find_by!(title: "R1B synthetic intake")
  raise "Settled ledger lost" unless intake.ai_spend_entries.find_by!(request_digest: "a" * 64).charged_ticks == 1200
  raise "Uncertain ledger lost" unless intake.ai_spend_entries.find_by!(request_digest: "b" * 64).status == "uncertain"
  summary = AiSpendLedger.spend_summary
  raise "Global hold was lost" unless summary[:held_ticks] == 30000 && summary[:billed_ticks] == 1200
  entry, fresh = AiSpendLedger.reserve!(project_intake: intake, operation: "synthetic_rollback",
    model: "synthetic_model", request_digest: "f" * 64)
  raise "Legacy reservation failed" unless fresh && entry.project_intake_id == intake.id
  AiSpendLedger.cancelled!(entry: entry)
  raise "Legacy cancellation failed" unless entry.reload.status == "cancelled"
  raise "Unexpected held total" unless AiSpendLedger.spend_summary[:held_ticks] == 30000
'
echo R1B_OLD_CODE_LEDGER_COMPATIBILITY=PASS
echo R1B_EPHEMERAL_PG18_REHEARSAL=PASS
echo REAL_PRODUCTION_DB_ACCESSED=FALSE
echo PAID_AI_CALLS=ZERO
