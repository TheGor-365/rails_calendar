#!/usr/bin/env python3
"""Read-only exact-source inventory and local PostgreSQL catalog evidence.
Does not boot Rails, install dependencies, read application rows or mutate DB.
"""
import os
import subprocess as sp
from pathlib import Path

ROOT = Path.home() / "rails_calendar_ai32_rehearsal_20261201"
INSTALLED = "34f1ad84ba3fde7da65be82e887bc4a60d6e80d8"
CANDIDATE = "0a863576a2a9d1c9fdcf3f6d5cbb2b638adc7bc4"
DB = "rails_calendar_ai32_20261201172708_25855"
PG = Path("/usr/lib/postgresql/16/bin/psql")
RUBY = Path.home() / ".asdf/installs/ruby/3.4.13/bin/ruby"

def require(condition, message):
    if not condition:
        raise SystemExit("STOP: " + message)

def out(args, **kwargs):
    return sp.check_output(args, text=True, **kwargs).strip()

os.chdir(ROOT)
require(out(["id", "-un"]) == "gor", "Wrong local user")
require(out(["git", "rev-parse", "HEAD"]) == INSTALLED, "Wrong review HEAD")
require(not out(["git", "status", "--porcelain"]), "Dirty review worktree")
require(out(["git", "rev-parse", CANDIDATE]) == CANDIDATE, "Candidate not fetched")

# Check actual Ruby syntax of the corrected test without loading it.
env = {k: v for k, v in os.environ.items() if not k.startswith(("BUNDLE", "GEM_", "RUBY"))}
test_source = sp.check_output(["git", "show", CANDIDATE + ":test/controllers/saved_task_timeline_test.rb"])
sp.run([str(RUBY), "-c"], input=test_source, env=env, check=True)
print("CORRECTED_TEST_SYNTAX=PASS", flush=True)

# Full tracked runtime inventory, including non-request consumers and raw SQL.
# Output paths and matching source lines, never local configuration or DB rows.
pattern = r"ActivityEvent|Activity::(Inbox|Presenter|Recorder)|activity_events|activity_event_reads|Calendar::OwnerActivity|visible_for_owner|record_saved_task!|task_items"
print("=== EXACT CANDIDATE RUNTIME CONSUMERS ===", flush=True)
result = sp.run(["git", "grep", "-nI", "-E", pattern, CANDIDATE, "--",
    "app", "lib", "config", "script", "bin", "db", "Rakefile"],
    text=True, capture_output=True)
require(result.returncode == 0, "Source inventory failed")
for line in result.stdout.splitlines():
    # Suppress actual secret-bearing lines even though this is committed code.
    if any(word in line.lower() for word in ("password", "secret", "api_key", "authorization:", "database_url", "token=")):
        print(line.split(":", 3)[0] + ":" + line.split(":", 3)[1] + ":" + line.split(":", 3)[2] + ": [REDACTED]")
    else:
        print(line.removeprefix(CANDIDATE + ":"))
print("EXACT_RUNTIME_INVENTORY_COLLECTED=PASS", flush=True)

pg_env = {k: v for k, v in os.environ.items() if not k.startswith("PG")}
pg_env.pop("DATABASE_URL", None)
pg_env["PGOPTIONS"] = "-c default_transaction_read_only=on -c statement_timeout=10000 -c search_path=public"
args = [str(PG), "-X", "-w", "-h", "/var/run/postgresql", "-p", "5432",
        "-U", "gor", "-d", DB, "-At", "-v", "ON_ERROR_STOP=1"]

def query(sql):
    return out(args + ["-c", sql], env=pg_env)

identity = query("SELECT current_database(), current_user, current_setting('server_version_num'), inet_server_addr() IS NULL, current_setting('transaction_read_only');").split("|")
require(len(identity) == 5 and identity[0] == DB and identity[1] == "gor"
        and identity[2].isdigit() and 160000 <= int(identity[2]) < 170000
        and identity[3:] == ["t", "on"], "Wrong database or non-read-only transaction")
print("LOCAL_PG16_READ_ONLY_IDENTITY=PASS", flush=True)
print("=== COLUMNS ===")
print(query("""SELECT table_name, column_name, data_type, is_nullable,
  COALESCE(character_maximum_length::text, '-')
  FROM information_schema.columns WHERE table_schema='public'
  AND table_name IN ('activity_events','activity_event_reads','invitation_draft_sessions')
  AND (table_name <> 'invitation_draft_sessions' OR column_name IN ('id','workspace_id','lock_version','created_at','updated_at'))
  ORDER BY table_name, ordinal_position;"""))
print("=== CONSTRAINTS ===")
print(query("""SELECT rel.relname, con.conname, con.contype, con.convalidated,
  pg_get_constraintdef(con.oid) FROM pg_constraint con
  JOIN pg_class rel ON rel.oid=con.conrelid
  JOIN pg_namespace ns ON ns.oid=rel.relnamespace
  WHERE ns.nspname='public' AND rel.relname IN ('activity_events','activity_event_reads')
  ORDER BY rel.relname, con.conname;"""))
print("=== INDEXES ===")
print(query("""SELECT tablename, indexname, indexdef FROM pg_indexes
  WHERE schemaname='public' AND tablename IN ('activity_events','activity_event_reads')
  ORDER BY tablename, indexname;"""))
print("=== UNIQUE INDEX VALIDITY ===")
print(query("""SELECT idx.relname, i.indisunique, i.indisvalid, i.indisready,
  i.indpred IS NULL, i.indexprs IS NULL
  FROM pg_index i JOIN pg_class idx ON idx.oid=i.indexrelid
  JOIN pg_namespace ns ON ns.oid=idx.relnamespace
  WHERE ns.nspname='public' AND idx.relname IN
    ('idx_activity_events_workspace_key','idx_activity_event_reads_owner_event')
  ORDER BY idx.relname;"""))
print("=== ACTIVITY MIGRATIONS ===")
print(query("""SELECT version FROM schema_migrations WHERE version IN
  ('20261121120000','20261121140000','20261203190000') ORDER BY version;"""))
print("CATALOG_EVIDENCE_COLLECTED=PASS")
print("No rows or credentials read; no writes performed. Evidence requires review before enabling writers.")
