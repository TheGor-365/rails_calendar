#!/usr/bin/env python3
"""Install exact CI-green Recovery only on the already isolated review :3004."""
import hashlib
import os
import re
import signal
import subprocess as sp
import tempfile
import time
from pathlib import Path

os.umask(0o077)
HOME = Path.home()
ROOT = HOME / "rails_calendar_ai32_rehearsal_20261201"
PRIVATE = HOME / ".local/share/rails-calendar"
RUNTIME = PRIVATE / "ai32-runtime"
BASE = "1c335748572e812ff4e48ac701d8f37a8e6f0f74"
NEXT = "2b18735ef63b128328ddbc7f442d2b1c3c84163d"
MIGRATION = "db/migrate/20261203190000_create_invitation_selection_checkpoints.rb"
VERSION = "20261203190000"
DB = "rails_calendar_ai32_20261201172708_25855"
SCRATCH = "rails_calendar_ai32_recovery_98c65387c419"
PG = Path("/usr/lib/postgresql/16/bin")
RUBY = HOME / ".asdf/installs/ruby/3.4.13/bin"
NODE = HOME / ".asdf/installs/nodejs/22.23.4/bin"
OLD = 1157215
SOURCE = 20484
ARGS = ["-h", "/var/run/postgresql", "-p", "5432", "-U", "gor", "-w"]
PG_ENV = {k: v for k, v in os.environ.items() if not k.startswith("PG")}
PG_ENV.pop("DATABASE_URL", None)
READ_ENV = dict(PG_ENV, PGOPTIONS="-c default_transaction_read_only=on")
ALLOWED = {
    "app/controllers/owner_invitation_drafts_controller.rb",
    "app/javascript/controllers/wa_invitation_workspace_controller.js",
    "app/models/invitation_draft_session.rb",
    "app/models/invitation_selection_checkpoint.rb",
    "app/services/invitation_draft/selection.rb",
    "app/services/invitation_draft/selection_recovery.rb",
    "app/views/owner_invitation_drafts/composer.html.erb",
    "config/routes.rb", MIGRATION,
    "docs/RAILS_CALENDAR_DELIVERY_CHECKLIST.md",
    "docs/RAILS_CALENDAR_EXECUTION_STATUS.md",
    "docs/WHITE_ATLAS_UI_CONTRACT_2026-11-15.md",
    "test/controllers/owner_invitation_drafts_test.rb",
    "test/system/invitation_workspace_browser_test.rb",
}
ALLOWED.update(f"config/locales/{lang}/invitation_recovery.yml" for lang in ("en", "ru", "hy", "es"))

def require(condition, message):
    if not condition:
        raise SystemExit("STOP: " + message)

def out(args, **kwargs):
    return sp.check_output(args, text=True, **kwargs).strip()

def run(args, **kwargs):
    sp.run(args, check=True, **kwargs)

def git(*args):
    return out(["git", *args])

def listeners(port):
    return set(map(int, re.findall(r"pid=(\d+)", out(
        ["ss", "-ltnp", "sport", "=", f":{port}"]))))

def http(port, path):
    return sp.run(["curl", "-q", "--noproxy", "*", "-s", "--max-time", "5",
                   "-o", "/dev/null", "-w", "%{http_code}",
                   f"http://127.0.0.1:{port}{path}"],
                  capture_output=True, text=True).stdout.strip()

def query(db, sql):
    return out([str(PG / "psql"), "-X", "-At", "-v", "ON_ERROR_STOP=1",
                *ARGS, "-d", db, "-c", sql], env=READ_ENV)

def identity(db):
    parts = query(db, "SELECT current_database(), current_user, current_setting('server_version_num'), inet_server_addr() IS NULL;").split("|")
    require(len(parts) == 4 and parts[0] == db and parts[1] == "gor"
            and parts[2].isdigit() and 160000 <= int(parts[2]) < 170000
            and parts[3] == "t", "Database identity failed")

def versions(db):
    return query(db, "SELECT version FROM schema_migrations ORDER BY version;").splitlines()

def snapshot():
    return (
        query(DB, "SELECT id, md5(row_to_json(d)::text) FROM invitation_draft_sessions d ORDER BY id;"),
        query(DB, "SELECT (SELECT count(*) FROM ai_spend_entries), (SELECT count(*) FROM client_request_invitations), (SELECT count(*) FROM project_intakes);")
    )

def sha(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()

def source_guard():
    require(listeners(3003) == {SOURCE} and http(3003, "/sign_in") == "200",
            "Source server guard failed")

def private_dir(path):
    require(path.is_dir() and not path.is_symlink() and path.stat().st_uid == os.getuid()
            and path.stat().st_mode & 0o077 == 0, "Private directory guard failed: " + path.name)

require(os.environ.get("RC_CONFIRM_REVIEW_RECOVERY_MIGRATION") == "YES",
        "Explicit review-only migration confirmation required")
require(out(["id", "-un"]) == "gor", "Wrong local user")
os.chdir(ROOT)
require(git("rev-parse", "HEAD") == BASE and not git("status", "--porcelain"),
        "Unexpected installed HEAD or dirty worktree")
run(["git", "merge-base", "--is-ancestor", BASE, NEXT])
run(["git", "merge-base", "--is-ancestor", NEXT, "FETCH_HEAD"])
run(["git", "diff", "--check", BASE, NEXT])
require(set(git("diff", "--name-only", BASE, NEXT).splitlines()) == ALLOWED,
        "Unexpected changed files")
require(git("rev-parse", f"{NEXT}:{MIGRATION}") ==
        "38648f25c6a36267792dcdda72465dea3f968428", "Migration differs from rehearsal")
require(listeners(3004) == {OLD} and Path(f"/proc/{OLD}/cwd").resolve() == ROOT.resolve(),
        "Review process guard failed")
source_guard()
require(http(3004, "/sign_in") == "200" and
        http(3004, "/workspace/invitation-composer?draft_id=2") == "401",
        "Review HTTP guard failed")

env = {}
for item in Path(f"/proc/{OLD}/environ").read_bytes().split(b"\0"):
    if b"=" in item:
        key, value = item.split(b"=", 1)
        env[os.fsdecode(key)] = os.fsdecode(value)
require(env.get("RAILS_ENV") == "development" and env.get("RACK_ENV") == "development"
        and env.get("RC_LOCAL_CLIENT_REQUESTS_ENABLED") == "true"
        and env.get("RC_GROK_ENABLED") == "false", "Review environment guard failed")
env["PATH"] = f"{RUBY}:{NODE}:" + env.get("PATH", "")
for executable in (RUBY / "ruby", RUBY / "bundle", NODE / "npm",
                   PG / "psql", PG / "pg_dump", PG / "pg_restore"):
    require(executable.is_file(), "Pinned executable missing: " + executable.name)
for cmd in ("psql", "pg_dump", "pg_restore"):
    require("(PostgreSQL) 16." in out([str(PG / cmd), "--version"]), "Wrong PG client version")
private_dir(PRIVATE)
# The runtime directory is covered by the private parent; do not change unrelated modes.
require(RUNTIME.is_dir() and not RUNTIME.is_symlink() and RUNTIME.stat().st_uid == os.getuid(),
        "Runtime directory guard failed")
identity(DB)
identity(SCRATCH)
require(VERSION in versions(SCRATCH) and
        query(SCRATCH, "SELECT count(*) FROM invitation_selection_checkpoints;") == "0",
        "Rehearsed scratch schema missing")
before_versions = versions(DB)
require(VERSION not in before_versions and
        query(DB, "SELECT to_regclass('public.invitation_selection_checkpoints') IS NULL;") == "t",
        "Review migration already applied; do not rerun")
before = snapshot()
require({"1", "2"}.issubset({line.split("|")[0] for line in before[0].splitlines()}),
        "Expected saved drafts missing")

backup = Path(tempfile.mkdtemp(prefix="ai32_recovery_review_", dir=PRIVATE))
log = backup / "installation.log"
print("PRIVATE_BACKUP_DIR:", backup, flush=True)

def logged(args):
    with log.open("a") as stream:
        result = sp.run(args, env=env, stdout=stream, stderr=sp.STDOUT)
    require(result.returncode == 0, "Command failed; private log: " + str(log))

runner = [str(RUBY / "ruby"), "bin/rails", "runner"]
guard = """
  c = ActiveRecord::Base.connection
  abort "Wrong DB" unless Rails.env.development? &&
    c.select_value("SELECT current_database()") == "rails_calendar_ai32_20261201172708_25855" &&
    c.select_value("SELECT current_user") == "gor" &&
    c.select_value("SELECT inet_server_addr()").nil? &&
    c.select_value("SHOW server_version_num").to_i.between?(160000, 169999) &&
    c.select_value("SHOW port").to_s == "5432"
  abort "Wrong storage" unless Rails.application.config.active_storage.service.to_s == "local"
  abort "Wrong pilot/provider flags" unless ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] == "true" &&
    ENV["RC_GROK_ENABLED"] == "false"
  context = ActiveRecord::Base.connection_pool.migration_context
  pending = context.migrations.map(&:version) - context.get_all_versions
"""
logged(runner + [guard + 'abort "Unexpected pending migrations" unless pending.empty?'])
logged([str(RUBY / "bundle"), "check"])
print("PREFLIGHT=PASS", flush=True)

# Fresh backup BEFORE stopping or migrating. Recheck all recorded canonical rows.
archive = backup / "database.dump"
run([str(PG / "pg_dump"), *ARGS, "-Fc", "-f", str(archive), DB], env=PG_ENV)
digest = sha(archive)
(backup / "SHA256SUMS").write_text(f"{digest}  database.dump\n")
(backup / "drafts-before.txt").write_text(before[0] + "\n")
(backup / "counts-before.txt").write_text(before[1] + "\n")
(backup / "schema-before.txt").write_text("\n".join(before_versions) + "\n")
with (backup / "archive-toc.txt").open("w") as stream:
    run([str(PG / "pg_restore"), "--list", str(archive)], stdout=stream)
run([str(PG / "pg_restore"), "--exit-on-error", "--file=/dev/null", str(archive)])
require(sha(archive) == digest and snapshot() == before and versions(DB) == before_versions,
        "Backup or baseline changed")
print("FRESH_BACKUP_CHECKSUM_AND_FULL_READ=PASS", flush=True)
source_guard()
require(listeners(3004) == {OLD}, "Review PID changed")
print("=== STOP REVIEW ONLY ===", flush=True)
os.kill(OLD, signal.SIGTERM)
for _ in range(60):
    if not listeners(3004):
        break
    time.sleep(.5)
require(not listeners(3004), "Review did not stop")
source_guard()
require(snapshot() == before and versions(DB) == before_versions, "Review data changed before checkout")

def build():
    logged([str(NODE / "npm"), "run", "build"])
    logged([str(NODE / "npm"), "run", "build:css"])

def start(label):
    stamp = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    logfile = RUNTIME / f"{label}-{stamp}.log"
    pidfile = RUNTIME / f"{label}-{stamp}.pid"
    with logfile.open("xb") as stream:
        proc = sp.Popen([str(RUBY / "ruby"), "bin/rails", "server", "-b", "127.0.0.1",
                         "-p", "3004", "-P", str(pidfile)], cwd=ROOT, env=env,
                        stdin=sp.DEVNULL, stdout=stream, stderr=sp.STDOUT, start_new_session=True)
    print("SERVER_LOG:", logfile, flush=True)
    for _ in range(60):
        require(proc.poll() is None, "Review startup failed")
        if http(3004, "/") == "200":
            return proc
        time.sleep(1)
    raise SystemExit("STOP: Review startup timed out")

# Pre-migration failures may safely restore old code and restart with captured env.
# Once migration starts, fail closed; never auto-drop a recovery table or restore over live data.
migration_started = False
try:
    run(["git", "checkout", "--detach", NEXT])
    logged([str(RUBY / "bundle"), "check"])
    logged(runner + [guard + 'abort "Wrong pending scope" unless pending == [20261203190000]'])
    build()
    require(not git("status", "--porcelain"), "Build changed tracked files")
    print("FRONTEND_BUILD=PASS", flush=True)
    source_guard()
    require(not listeners(3004) and snapshot() == before and versions(DB) == before_versions,
            "Review pre-migration baseline changed")
    migration_started = True
    logged(runner + [guard + """
      abort "Wrong pending scope" unless pending == [20261203190000]
      context.run(:up, 20261203190000)
      abort "Migration not recorded" unless context.get_all_versions.include?(20261203190000)
    """])
    require(versions(DB) == sorted(before_versions + [VERSION]), "Migration ledger mismatch")
    require(query(DB, "SELECT count(*) FROM invitation_selection_checkpoints;") == "0",
            "Recovery table should start empty")
    require(snapshot() == before, "Canonical records changed after migration")
    logged(runner + [guard + 'abort "Pending migrations" unless pending.empty?'])
    print("REVIEW_SINGLE_MIGRATION_UP=PASS", flush=True)
    process = start("recovery-review")
    for path, expected in [
        ("/", "200"), ("/sign_in", "200"), ("/services", "200"),
        ("/workspace/invitation-composer?draft_id=2", "401"),
        ("/workspace/invitation-history", "401"),
        ("/workspace/invitation-drafts/2/selection_checkpoint", "401"),
    ]:
        status = http(3004, path)
        print(f"{path}: HTTP {status}")
        require(status == expected, "Unexpected HTTP status")
    require(listeners(3004) == {process.pid}, "Review PID mismatch")
    source_guard()
    require(git("rev-parse", "HEAD") == NEXT and not git("status", "--porcelain"),
            "Final worktree changed")
    after = snapshot()
    require(after == before and sha(archive) == digest, "Final baseline mismatch")
    require(versions(DB) == sorted(before_versions + [VERSION]) and
            query(DB, "SELECT count(*) FROM invitation_selection_checkpoints;") == "0",
            "Final recovery schema mismatch")
    (backup / "drafts-after.txt").write_text(after[0] + "\n")
    (backup / "counts-after.txt").write_text(after[1] + "\n")
    print("REVIEW_PID:", process.pid)
    print("CANONICAL_DRAFTS_AND_SELECTED_COUNTS_UNCHANGED=PASS")
    print("SOURCE_SERVER_PRESERVED=PASS")
    print("AI32_RECOVERY_REVIEW_LOCAL=PASS")
except (Exception, SystemExit, KeyboardInterrupt):
    if not migration_started and not listeners(3004) and not git("status", "--porcelain") and versions(DB) == before_versions:
        print("Pre-migration failure: attempting old-code restart only.", flush=True)
        try:
            run(["git", "checkout", "--detach", BASE])
            build()
            proc = start("recovery-pre-migration-rollback")
            print("OLD_REVIEW_RESTARTED_PID:", proc.pid, flush=True)
        except (Exception, SystemExit, KeyboardInterrupt):
            print("Old-code restart failed; inspect private installation log.", flush=True)
    else:
        print("STOP: no automatic database rollback; inspect local state and private log.", flush=True)
    raise
