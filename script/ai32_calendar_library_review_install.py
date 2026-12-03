#!/usr/bin/env python3
"""Install exact CI-green calendar/library/journal only on isolated review :3004; no migration."""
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
BASE = "2b18735ef63b128328ddbc7f442d2b1c3c84163d"
NEXT = "34f1ad84ba3fde7da65be82e887bc4a60d6e80d8"
MIGRATION = "db/migrate/20261203190000_create_invitation_selection_checkpoints.rb"
VERSION = "20261203190000"
DB = "rails_calendar_ai32_20261201172708_25855"
PG = Path("/usr/lib/postgresql/16/bin")
RUBY = HOME / ".asdf/installs/ruby/3.4.13/bin"
NODE = HOME / ".asdf/installs/nodejs/22.23.4/bin"
OLD = 1233925
SOURCE = 20484
ARGS = ["-h", "/var/run/postgresql", "-p", "5432", "-U", "gor", "-w"]
PG_ENV = {k: v for k, v in os.environ.items() if not k.startswith("PG")}
PG_ENV.pop("DATABASE_URL", None)
READ_ENV = dict(PG_ENV, PGOPTIONS="-c default_transaction_read_only=on")
ALLOWED = {
    "Gemfile",
    "Gemfile.lock",
    "app/assets/stylesheets/_wa_calendar_actions.scss",
    "app/controllers/owner_activity_events_controller.rb",
    "app/controllers/owner_artifacts_controller.rb",
    "app/controllers/pages_controller.rb",
    "app/services/calendar/owner_activity.rb",
    "app/views/owner_activity_events/index.html.erb",
    "app/views/owner_artifacts/index.html.erb",
    "app/views/owner_invitation_drafts/_record_link.html.erb",
    "app/views/owner_invitation_drafts/_records.html.erb",
    "app/views/pages/home.html.erb",
    "config/locales/en/calendar_invitation_drafts.yml",
    "config/locales/en/saved_task_projections.yml",
    "config/locales/es/calendar_invitation_drafts.yml",
    "config/locales/es/saved_task_projections.yml",
    "config/locales/hy/calendar_invitation_drafts.yml",
    "config/locales/hy/saved_task_projections.yml",
    "config/locales/ru/calendar_invitation_drafts.yml",
    "config/locales/ru/saved_task_projections.yml",
    "docs/RAILS_CALENDAR_DELIVERY_CHECKLIST.md",
    "docs/RAILS_CALENDAR_EXECUTION_STATUS.md",
    "script/ai32_recovery_pg16_rehearsal.py",
    "script/ai32_recovery_review_install.py",
    "test/controllers/owner_invitation_drafts_test.rb",
}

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
        query(DB, "SELECT (SELECT count(*) FROM ai_spend_entries), (SELECT count(*) FROM client_request_invitations), (SELECT count(*) FROM project_intakes);"),
        query(DB, "SELECT id, md5(row_to_json(c)::text) FROM invitation_selection_checkpoints c ORDER BY id;")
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

require(os.environ.get("RC_CONFIRM_REVIEW_CUMULATIVE_UPDATE") == "YES",
        "Explicit review-only cumulative update confirmation required")
require(out(["id", "-un"]) == "gor", "Wrong local user")
os.chdir(ROOT)
require(git("rev-parse", "HEAD") == BASE and not git("status", "--porcelain"),
        "Unexpected installed HEAD or dirty worktree")
run(["git", "merge-base", "--is-ancestor", BASE, NEXT])
run(["git", "merge-base", "--is-ancestor", NEXT, "FETCH_HEAD"])
run(["git", "diff", "--check", BASE, NEXT])
actual_files = set(git("diff", "--name-only", BASE, NEXT).splitlines())
if actual_files != ALLOWED:
    print("MISSING_FROM_DIFF:", sorted(ALLOWED - actual_files), flush=True)
    print("UNEXPECTED_IN_DIFF:", sorted(actual_files - ALLOWED), flush=True)
    require(False, "Unexpected changed files")
print("EXACT_CHANGED_FILE_ALLOWLIST=PASS", flush=True)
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
# A running Rails process may carry Bundler's bootstrapping environment.
# Fresh Ruby/Bundler commands must not preload the previous bundle or its setup.
for key in list(env):
    if key.startswith("BUNDLER_ORIG_") or key in {
        "RUBYOPT", "RUBYLIB", "BUNDLE_BIN_PATH", "BUNDLER_VERSION", "BUNDLER_SETUP"
    }:
        env.pop(key, None)
env["PATH"] = f"{RUBY}:{NODE}:" + env.get("PATH", "")
env["BUNDLE_GEMFILE"] = str(ROOT / "Gemfile")
env["BUNDLE_FROZEN"] = "true"
env["BUNDLE_CLEAN"] = "false"
app_config = Path(env.get("BUNDLE_APP_CONFIG") or str(ROOT / ".bundle"))
env["BUNDLE_APP_CONFIG"] = str((ROOT / app_config).resolve())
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
before_versions = versions(DB)
require(VERSION in before_versions and
        query(DB, "SELECT to_regclass('public.invitation_selection_checkpoints') IS NOT NULL;") == "t",
        "Installed Recovery schema missing; do not migrate")
before = snapshot()
require({"1", "2"}.issubset({line.split("|")[0] for line in before[0].splitlines()}),
        "Expected saved drafts missing")

backup = Path(tempfile.mkdtemp(prefix="ai32_recovery_review_", dir=PRIVATE))
log = backup / "installation.log"
print("PRIVATE_BACKUP_DIR:", backup, flush=True)

def logged(args, label=None, command_env=None):
    label = label or Path(args[0]).name
    print("PHASE:", label, flush=True)
    with log.open("a") as stream:
        stream.write("\n=== " + label + " ===\n")
        stream.flush()
        result = sp.run(args, env=env if command_env is None else command_env,
                        stdout=stream, stderr=sp.STDOUT)
    require(result.returncode == 0, f"{label} failed (exit {result.returncode}); private log: {log}")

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
(backup / "checkpoints-before.txt").write_text(before[2] + "\n")
(backup / "schema-before.txt").write_text("\n".join(before_versions) + "\n")
with (backup / "archive-toc.txt").open("w") as stream:
    run([str(PG / "pg_restore"), "--list", str(archive)], stdout=stream)
run([str(PG / "pg_restore"), "--exit-on-error", "--file=/dev/null", str(archive)])
require(sha(archive) == digest and snapshot() == before and versions(DB) == before_versions,
        "Backup or baseline changed")
print("FRESH_BACKUP_CHECKSUM_AND_FULL_READ=PASS", flush=True)

# Prepare the exact target bundle while BOTH existing servers stay online.
# These manifests contain no relative path/git gems; preserve configured gem
# locations, forbid lockfile changes and explicitly disable gem cleanup.
stage = backup / "target-bundle"
stage.mkdir(mode=0o700)
manifests = ("Gemfile", "Gemfile.lock")
for name in manifests:
    (stage / name).write_bytes(sp.check_output(["git", "show", f"{NEXT}:{name}"]))

def verify_manifests():
    for name in manifests:
        require(git("hash-object", str(stage / name)) == git("rev-parse", f"{NEXT}:{name}"),
                "Staged manifest changed: " + name)

verify_manifests()
stage_env = dict(env, BUNDLE_GEMFILE=str(stage / "Gemfile"))
bundle = str(RUBY / "bundle")
rack_probe = [bundle, "exec", str(RUBY / "ruby"), "-e",
              'require "rack"; abort "Wrong Rack" unless Gem.loaded_specs.fetch("rack").version.to_s == "3.2.9"; puts "Rack 3.2.9 loaded"']

def ensure_target_bundle(command_env, label):
    print("PHASE:", label + " bundle check", flush=True)
    with log.open("a") as stream:
        stream.write("\n=== " + label + " bundle check ===\n")
        stream.flush()
        check = sp.run([bundle, "check"], env=command_env,
                       stdout=stream, stderr=sp.STDOUT)
    if check.returncode != 0:
        logged([bundle, "install"], label + " frozen bundle install", command_env)
    logged([bundle, "check"], label + " final bundle check", command_env)
    logged(rack_probe, label + " Rack activation", command_env)

ensure_target_bundle(stage_env, "STAGED_TARGET")
verify_manifests()
require(git("rev-parse", "HEAD") == BASE and not git("status", "--porcelain"),
        "Staging changed review worktree")
require(listeners(3004) == {OLD} and http(3004, "/sign_in") == "200",
        "Review changed during dependency preparation")
source_guard()
require(snapshot() == before and versions(DB) == before_versions and sha(archive) == digest,
        "Baseline changed during dependency preparation")
print("TARGET_RACK_PREPARED_WHILE_SERVERS_ONLINE=PASS", flush=True)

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

# No schema changes are permitted. Restart old code only on a verified unchanged baseline.
try:
    source_guard()
    require(listeners(3004) == {OLD} and Path(f"/proc/{OLD}/cwd").resolve() == ROOT.resolve(),
            "Review PID or worktree changed")
    require(snapshot() == before and versions(DB) == before_versions,
            "Review baseline changed before stop")
    print("=== STOP REVIEW ONLY ===", flush=True)
    os.kill(OLD, signal.SIGTERM)
    for _ in range(60):
        if not listeners(3004):
            break
        time.sleep(.5)
    require(not listeners(3004), "Review did not stop")
    source_guard()
    require(snapshot() == before and versions(DB) == before_versions, "Review data changed before checkout")
    run(["git", "checkout", "--detach", NEXT])
    # Recheck using the real worktree manifest/config. Never assume that a
    # successful staged bundle check proves activation in the application.
    ensure_target_bundle(env, "CHECKED_OUT_TARGET")
    logged(runner + [guard + """
      abort "Pending migrations" unless pending.empty?
      abort "Wrong Rack" unless Gem.loaded_specs.fetch("rack").version.to_s == "3.2.9"
    """], "CHECKED_OUT_TARGET Rails DB/schema/Rack guard")
    print("RACK_3_2_9_AND_SCHEMA=PASS", flush=True)
    build()
    require(not git("status", "--porcelain"), "Build or bundle changed tracked files")
    print("FRONTEND_BUILD=PASS", flush=True)
    source_guard()
    require(not listeners(3004) and snapshot() == before and versions(DB) == before_versions,
            "Review baseline changed before restart")
    process = start("calendar-library-review")
    for path, expected in [
        ("/", "200"), ("/sign_in", "200"), ("/services", "200"),
        ("/workspace/invitation-composer?draft_id=2", "401"),
        ("/workspace/invitation-history", "401"),
        ("/workspace/invitation-drafts/2/selection_checkpoint", "401"),
        ("/workspace/library", "401"), ("/workspace/activity", "401"),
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
    require(versions(DB) == before_versions, "Unexpected schema change")
    (backup / "drafts-after.txt").write_text(after[0] + "\n")
    (backup / "counts-after.txt").write_text(after[1] + "\n")
    (backup / "checkpoints-after.txt").write_text(after[2] + "\n")
    print("REVIEW_PID:", process.pid)
    print("CANONICAL_DRAFTS_RECOVERY_AND_SELECTED_COUNTS_UNCHANGED=PASS")
    print("SOURCE_SERVER_PRESERVED=PASS")
    print("AI32_CALENDAR_LIBRARY_JOURNAL_LOCAL=PASS")
except (Exception, SystemExit, KeyboardInterrupt):
    if not listeners(3004) and not git("status", "--porcelain") and versions(DB) == before_versions and snapshot() == before:
        print("Update failure: attempting verified old-code restart only.", flush=True)
        try:
            source_guard()
            run(["git", "checkout", "--detach", BASE])
            logged([str(RUBY / "bundle"), "check"])
            build()
            proc = start("calendar-library-update-rollback")
            print("OLD_REVIEW_RESTARTED_PID:", proc.pid, flush=True)
        except (Exception, SystemExit, KeyboardInterrupt):
            print("Old-code restart failed; inspect private installation log.", flush=True)
    else:
        print("STOP: no automatic database rollback; inspect local state and private log.", flush=True)
    raise
