#!/usr/bin/env python3
"""Private local PG16 rehearsal only. No review migration, restart or provider."""
import hashlib
import os
import re
import secrets
import subprocess as sp
import tempfile
from pathlib import Path

os.umask(0o077)
HOME = Path.home()
ROOT = HOME / "rails_calendar_ai32_rehearsal_20261201"
PRIVATE = HOME / ".local/share/rails-calendar"
ARCHIVE_DIR = PRIVATE / "wa2_ib4svgxk"
ARCHIVE = ARCHIVE_DIR / "database.dump"
INSTALLED = "1c335748572e812ff4e48ac701d8f37a8e6f0f74"
BACKEND = "9aeda040cc2992978822ebe2f5613eb2e8783872"
UI = "2b18735ef63b128328ddbc7f442d2b1c3c84163d"
MIGRATION = "db/migrate/20261203190000_create_invitation_selection_checkpoints.rb"
VERSION = "20261203190000"
REVIEW = "rails_calendar_ai32_20261201172708_25855"
PG = Path("/usr/lib/postgresql/16/bin")
RUBY = HOME / ".asdf/installs/ruby/3.4.13/bin"
NODE = HOME / ".asdf/installs/nodejs/22.23.4/bin"
BRANCH = "feat/rc0551f-c21c-live-owner-ai-chat-2026-11-18"
PG_ARGS = ["-h", "/var/run/postgresql", "-p", "5432", "-U", "gor", "-w"]

def require(ok, message):
    if not ok:
        raise SystemExit("STOP: " + message)

def out(args, **kwargs):
    return sp.check_output(args, text=True, **kwargs).strip()

def run(args, **kwargs):
    sp.run(args, check=True, **kwargs)

def sha(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()

def listeners(port):
    return set(map(int, re.findall(r"pid=(\d+)", out(
        ["ss", "-ltnp", "sport", "=", f":{port}"]))))

def http(port, path):
    return out(["curl", "-q", "--noproxy", "*", "-sS", "--max-time", "5",
                "-o", "/dev/null", "-w", "%{http_code}",
                f"http://127.0.0.1:{port}{path}"])

def git(*args):
    return out(["git", "-C", str(ROOT), *args])

# All database subprocesses use an explicit Unix socket and a scrubbed env.
PG_ENV = {k: v for k, v in os.environ.items() if not k.startswith("PG")}
PG_ENV.pop("DATABASE_URL", None)
PG_ENV.pop("PSQLRC", None)
READ_ENV = dict(PG_ENV, PGOPTIONS="-c default_transaction_read_only=on")
IDENTITY = "SELECT current_database() || '|' || current_user || '|' || current_setting('server_version_num') || '|' || CASE WHEN inet_server_addr() IS NULL THEN 'socket' ELSE 'tcp' END"
DRAFTS = "SELECT id, md5(row_to_json(d)::text) FROM invitation_draft_sessions d ORDER BY id;"
TWO = "SELECT id, md5(row_to_json(d)::text) FROM invitation_draft_sessions d WHERE id IN (1,2) ORDER BY id;"
VERSIONS = "SELECT version FROM schema_migrations ORDER BY version;"
ABSENT = "SELECT to_regclass('public.invitation_selection_checkpoints') IS NULL;"
COUNTS = "SELECT (SELECT count(*) FROM ai_spend_entries), (SELECT count(*) FROM client_request_invitations), (SELECT count(*) FROM project_intakes);"

def query(db, sql, *, write=False):
    return out([str(PG / "psql"), "-X", "-At", "-v", "ON_ERROR_STOP=1",
                *PG_ARGS, "-d", db, "-c", sql],
               env=PG_ENV if write else READ_ENV)

def identity(db):
    parts = query(db, IDENTITY).split("|")
    require(len(parts) == 4 and parts[0] == db and parts[1] == "gor"
            and parts[2].isdigit() and 160000 <= int(parts[2]) < 170000
            and parts[3] == "socket", "DB identity mismatch")

def review_snapshot():
    identity(REVIEW)
    require(query(REVIEW, ABSENT) == "t", "Review already has Recovery table")
    return (query(REVIEW, DRAFTS), query(REVIEW, VERSIONS), query(REVIEW, COUNTS))

def verify_servers():
    require(listeners(3003) == {20484}, "Source listener changed")
    require(listeners(3004) == {1157215}, "Review listener changed")
    require(http(3003, "/sign_in") == "200" and http(3004, "/sign_in") == "200",
            "Server HTTP guard failed")
    require(http(3004, "/workspace/invitation-composer?draft_id=2") == "401",
            "Protected composer guard failed")
    require(Path("/proc/1157215/cwd").resolve() == ROOT.resolve(), "Review directory changed")
    env = dict(v.split(b"=", 1) for v in
               Path("/proc/1157215/environ").read_bytes().split(b"\0") if b"=" in v)
    require(env.get(b"RAILS_ENV") == b"development" and
            env.get(b"RC_LOCAL_CLIENT_REQUESTS_ENABLED") == b"true" and
            env.get(b"RC_GROK_ENABLED") == b"false", "Review pilot/Grok guard failed")
    require(git("rev-parse", "HEAD") == INSTALLED and not git("status", "--porcelain"),
            "Installed worktree changed")

require(out(["id", "-un"]) == "gor", "Wrong local user")
require(os.environ.get("RC_CONFIRM_PRIVATE_SCRATCH_REHEARSAL") == "YES",
        "Explicit scratch restore/migration confirmation required")
require(ROOT.is_dir() and not ROOT.is_symlink(), "Missing review directory")
for cmd in ("psql", "createdb", "pg_restore"):
    require((PG / cmd).is_file() and "(PostgreSQL) 16." in out([str(PG / cmd), "--version"]),
            "Pinned PG16 client required")
require((RUBY / "ruby").is_file() and (RUBY / "bundle").is_file(), "Pinned Ruby required")
verify_servers()
review_before = review_snapshot()

print("PREFLIGHT=PASS", flush=True)
for p in (PRIVATE, ARCHIVE_DIR, ARCHIVE, ARCHIVE_DIR / "SHA256SUMS",
          ARCHIVE_DIR / "drafts-before.txt", ARCHIVE_DIR / "drafts-after.txt"):
    require(p.exists() and not p.is_symlink() and p.stat().st_uid == os.getuid(),
            "Backup path/ownership guard failed")
    info = p.stat()
    require(p.is_dir() if p in (PRIVATE, ARCHIVE_DIR) else p.is_file() and info.st_nlink == 1,
            f"Backup path type/link guard failed: {p.name}")
    require(info.st_mode & 0o077 == 0,
            f"Backup path not private: {p.name} (mode {info.st_mode & 0o777:04o})")
expected = (ARCHIVE_DIR / "SHA256SUMS").read_text().split()
require(len(expected) == 2 and expected[1] == "database.dump"
        and re.fullmatch(r"[0-9a-f]{64}", expected[0]), "Unexpected checksum manifest")
require(sha(ARCHIVE) == expected[0], "Archive checksum mismatch")
baseline_two = (ARCHIVE_DIR / "drafts-before.txt").read_text().strip()
require(baseline_two == (ARCHIVE_DIR / "drafts-after.txt").read_text().strip()
        and [line.split("|")[0] for line in baseline_two.splitlines()] == ["1", "2"],
        "Backup draft baseline mismatch")
print("EXISTING_ARCHIVE_CHECKSUM=PASS", flush=True)

run(["git", "-C", str(ROOT), "merge-base", "--is-ancestor", BACKEND, UI])
run(["git", "-C", str(ROOT), "merge-base", "--is-ancestor", UI, "FETCH_HEAD"])
require(git("rev-parse", f"{BACKEND}:{MIGRATION}") ==
        git("rev-parse", f"{UI}:{MIGRATION}") ==
        "38648f25c6a36267792dcdda72465dea3f968428", "Migration blob mismatch")
require(git("diff", "--name-only", INSTALLED, BACKEND, "--", "db/migrate") == MIGRATION,
        "Unexpected migration scope")

folder = Path(tempfile.mkdtemp(prefix="ai32_recovery_rehearsal_", dir=PRIVATE))
checkout = folder / "checkout"
log = folder / "rehearsal.log"
scratch = "rails_calendar_ai32_recovery_" + secrets.token_hex(6)
require(re.fullmatch(r"rails_calendar_ai32_recovery_[0-9a-f]{12}", scratch)
        and scratch != REVIEW, "Scratch naming guard")
print("PRIVATE_REHEARSAL_DIR:", folder, flush=True)
print("SCRATCH_DB:", scratch, flush=True)

def logged(args, **kwargs):
    with log.open("a") as stream:
        result = sp.run(args, stdout=stream, stderr=sp.STDOUT, **kwargs)
    require(result.returncode == 0, "Command failed; private log: " + str(log))

# The checked-out backend has exact green CI. UI CI is an independent gate.
logged(["git", "-C", str(ROOT), "worktree", "add", "--detach", str(checkout), BACKEND])
require(out(["git", "-C", str(checkout), "rev-parse", "HEAD"]) == BACKEND,
        "Scratch checkout mismatch")
# Fresh unique DB, no --clean, --create, --force or drop of existing DB.
logged([str(PG / "createdb"), *PG_ARGS, "--template=template0", scratch], env=PG_ENV)
identity(scratch)
query(scratch, f'REVOKE ALL ON DATABASE "{scratch}" FROM PUBLIC;', write=True)
logged([str(PG / "pg_restore"), *PG_ARGS, "--dbname", scratch,
        "--exit-on-error", "--single-transaction", "--no-owner", "--no-privileges",
        str(ARCHIVE)], env=PG_ENV)
identity(scratch)
require(query(scratch, ABSENT) == "t" and VERSION not in query(scratch, VERSIONS).splitlines(),
        "Unexpected restored schema")
require(query(scratch, TWO) == baseline_two, "Restored draft fingerprints differ")
scratch_drafts = query(scratch, DRAFTS)
scratch_versions = query(scratch, VERSIONS)
scratch_counts = query(scratch, COUNTS)
print("ACTUAL_PG16_RESTORE=PASS", flush=True)

# No inherited provider key, production URL, mail credentials or review DB URL.
env = {
    "HOME": str(HOME), "USER": "gor", "LOGNAME": "gor",
    "PATH": f"{RUBY}:{NODE}:/usr/local/bin:/usr/bin:/bin",
    "LANG": os.environ.get("LANG", "C.UTF-8"),
    "RAILS_ENV": "development", "RACK_ENV": "development",
    "RC_GROK_ENABLED": "false", "RC_LOCAL_CLIENT_REQUESTS_ENABLED": "false",
    "RC_LOCAL_DEV_DATABASE_URL": f"postgresql://gor@localhost/{scratch}?host=%2Fvar%2Frun%2Fpostgresql",
    "RC_EXPECTED_SCRATCH_DB": scratch,
    "SECRET_KEY_BASE": secrets.token_hex(64),
    "RAILS_LOG_LEVEL": "warn",
}
runner = [str(RUBY / "ruby"), "bin/rails", "runner"]
logged([str(RUBY / "bundle"), "check"], cwd=checkout, env=env)
guard = """
  c = ActiveRecord::Base.connection
  abort "Wrong Rails DB" unless Rails.env.development? &&
    c.select_value("SELECT current_database()") == ENV.fetch("RC_EXPECTED_SCRATCH_DB") &&
    c.select_value("SELECT current_user") == "gor" &&
    c.select_value("SELECT inet_server_addr()").nil? &&
    c.select_value("SHOW server_version_num").to_i.between?(160000, 169999) &&
    c.select_value("SHOW port").to_s == "5432"
  abort "Provider enabled" unless ENV["RC_GROK_ENABLED"] == "false"
  context = ActiveRecord::Base.connection_pool.migration_context
"""
logged(runner + [guard + """
  pending = context.migrations.map(&:version) - context.get_all_versions
  abort "Unexpected pending migrations" unless pending == [20261203190000]
"""], cwd=checkout, env=env)

def unchanged():
    require(query(scratch, DRAFTS) == scratch_drafts and
            query(scratch, COUNTS) == scratch_counts, "Canonical scratch data changed")

def migrate(direction):
    require(direction in ("up", "down"), "Wrong direction")
    identity(scratch)
    logged(runner + [guard + f"\n  context.run(:{direction}, {VERSION})\n"],
           cwd=checkout, env=env)
    unchanged()
    actual = query(scratch, VERSIONS).splitlines()
    expected_versions = scratch_versions.splitlines()
    if direction == "up":
        expected_versions = sorted(expected_versions + [VERSION])
        require(query(scratch, ABSENT) == "f", "Checkpoint table missing")
        require(query(scratch, "SELECT count(*) FROM invitation_selection_checkpoints;") == "0",
                "Unexpected checkpoint rows")
    else:
        require(query(scratch, ABSENT) == "t", "Rollback left checkpoint table")
    require(actual == expected_versions, "Migration ledger mismatch")
    print(f"MIGRATION_{direction.upper()}=PASS", flush=True)

migrate("up")
# Exercise DB constraints in a transaction on scratch; no persisted test data.
query(scratch, """
BEGIN;
DO $test$
BEGIN
  INSERT INTO invitation_selection_checkpoints
    (invitation_draft_session_id, base_revision, version, catalog_digest, locale,
     selection_payload, created_at, updated_at)
    VALUES (2, 0, repeat('a',32), repeat('b',64), 'ru', '{}'::jsonb, now(), now());
  BEGIN
    INSERT INTO invitation_selection_checkpoints
      (invitation_draft_session_id, base_revision, version, catalog_digest, locale,
       selection_payload, created_at, updated_at)
      VALUES (2, 0, repeat('c',32), repeat('b',64), 'ru', '{}'::jsonb, now(), now());
    RAISE EXCEPTION 'Unique parent constraint missing';
  EXCEPTION WHEN unique_violation THEN NULL;
  END;
  BEGIN
    UPDATE invitation_selection_checkpoints SET base_revision = -1
      WHERE invitation_draft_session_id = 2;
    RAISE EXCEPTION 'Revision constraint missing';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    UPDATE invitation_selection_checkpoints SET selection_payload = '[]'::jsonb
      WHERE invitation_draft_session_id = 2;
    RAISE EXCEPTION 'Object constraint missing';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    UPDATE invitation_selection_checkpoints SET selection_payload =
      jsonb_build_object('synthetic', repeat('x',16001)) WHERE invitation_draft_session_id = 2;
    RAISE EXCEPTION 'Payload size constraint missing';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
      WHERE conrelid = 'invitation_selection_checkpoints'::regclass
        AND confrelid = 'invitation_draft_sessions'::regclass
        AND contype = 'f' AND confdeltype = 'c') THEN
    RAISE EXCEPTION 'Cascade FK missing';
  END IF;
END
$test$;
ROLLBACK;
""", write=True)
require(query(scratch, "SELECT count(*) FROM invitation_selection_checkpoints;") == "0",
        "Constraint fixture not rolled back")
unchanged()
print("CHECKPOINT_DB_CONSTRAINTS=PASS", flush=True)
migrate("down")
migrate("up")
require(sha(ARCHIVE) == expected[0], "Original archive changed")
require(review_snapshot() == review_before, "Review data changed during rehearsal")
verify_servers()
print("RESTORED_DRAFTS_UNCHANGED=PASS")
print("REVIEW_DRAFTS_SCHEMA_COUNTS_UNCHANGED=PASS")
print("SOURCE_AND_REVIEW_SERVERS_PRESERVED=PASS")
print("AI32_RECOVERY_PG16_REHEARSAL=PASS")
print("Scratch DB and private checkout retained for inspection; no automatic deletion.")
