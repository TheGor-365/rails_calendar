#!/usr/bin/env python3
"""Update isolated review :3004 only; retain the current migrated database."""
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
BASE = "07f4d1907bee4963e233f75de20cddb87b6bcbd0"
NEXT = "c811c6735c4e0f90c62adc96a3a9be2947fda642"
MIGRATION = "db/migrate/20261206120000_add_contextual_source_to_intake_requirement_sets.rb"
VERSION = "20261206120000"
DB = "rc_ai45_contextual_20261205225922_41d7652e"
PG = Path("/usr/lib/postgresql/16/bin")
RUBY = HOME / ".asdf/installs/ruby/3.4.13/bin"
NODE = HOME / ".asdf/installs/nodejs/22.23.4/bin"
OLD = 3587108
SOURCE = 20484
ARGS = ["-h", "/var/run/postgresql", "-p", "5432", "-U", "gor", "-w"]
PG_ENV = {"HOME": str(HOME), "PATH": "/usr/bin:/bin"}
READ_ENV = dict(PG_ENV, PGOPTIONS="-c default_transaction_read_only=on")
ALLOWED = {
    "AGENTS.md",
    "app/assets/stylesheets/_rc_workspace_surface.scss",
    "app/javascript/controllers/wa_invitation_workspace_controller.js",
    "app/services/invitation_draft/protocol.rb",
    "app/views/owner_invitation_drafts/_document_pair.html.erb",
    "app/views/owner_invitation_drafts/composer.html.erb",
    "app/views/shared/_client_document_presentation.html.erb",
    "config/locales/en/invitation_workspace.yml",
    "config/locales/es/invitation_workspace.yml",
    "config/locales/hy/invitation_workspace.yml",
    "config/locales/ru/invitation_workspace.yml",
    "docs/RAILS_CALENDAR_DELIVERY_CHECKLIST.md",
    "docs/RAILS_CALENDAR_EXECUTION_STATUS.md",
    "docs/WHITE_ATLAS_UI_CONTRACT_2026-11-15.md",
    "docs/WHITE_ATLAS_VISUAL_REFERENCES_2026-12-06.md",
    "docs/white_atlas_references/2026-12-06/01-cabinet.jpg",
    "docs/white_atlas_references/2026-12-06/02-profile-dialog.jpg",
    "docs/white_atlas_references/2026-12-06/03-profile-chips.jpg",
    "docs/white_atlas_references/2026-12-06/04-nested-ai-dialog.jpg",
    "docs/white_atlas_references/2026-12-06/05-knowledge-sources.jpg",
    "docs/white_atlas_references/2026-12-06/06-capabilities.jpg",
    "docs/white_atlas_references/2026-12-06/07-profile-interview.jpg",
    "docs/white_atlas_references/2026-12-06/08-ai-ledger.jpg",
    "docs/white_atlas_references/2026-12-06/09-history.jpg",
    "docs/white_atlas_references/2026-12-06/10-notifications.jpg",
    "docs/white_atlas_references/2026-12-06/11-library.jpg",
    "docs/white_atlas_references/2026-12-06/12-calendar-month.jpg",
    "docs/white_atlas_references/2026-12-06/13-calendar-day.jpg",
    "docs/white_atlas_references/2026-12-06/14-b1-rejected.jpg",
    "script/ai45_b1_prepare.rb",
    "script/ai45_client_detail_update.py",
    "test/services/invitation_draft/protocol_test.rb",
    "test/system/e2_client_invitation_browser_test.rb",
    "test/system/invitation_workspace_browser_test.rb",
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

def sha(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()

def source_guard():
    require(listeners(3003) == {SOURCE} and http(3003, "/sign_in") == "200",
            "Source server guard failed")

def private_dir(path):
    require(path.is_dir() and not path.is_symlink() and path.stat().st_uid == os.getuid()
            and path.stat().st_mode & 0o077 == 0, "Private directory guard failed: " + path.name)


FINGERPRINT_SQL = """BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SELECT format(
 'SELECT %L || ''|'' || count(*) || ''|'' || md5(COALESCE(string_agg(md5(to_jsonb(t)::text), '''' ORDER BY md5(to_jsonb(t)::text)), '''')) FROM %I.%I t;',
 schemaname || '.' || tablename, schemaname, tablename)
FROM pg_tables WHERE schemaname='public' ORDER BY tablename \\gexec
COMMIT;
"""

require(os.environ.get("RC_CONFIRM_AI45_WA25_B1_UPDATE") == "YES",
        "Explicit review update confirmation required")
require(os.environ.get("RC_VERIFIED_CI_SHA") == NEXT,
        "Exact target CI must be verified externally before execution")
require(out(["id", "-un"]) == "gor", "Wrong local account")
os.chdir(ROOT)
private_dir(PRIVATE)
require(git("rev-parse", "HEAD") == BASE and not git("status", "--porcelain"),
        "Unexpected checkout or dirty worktree")
run(["git", "merge-base", "--is-ancestor", BASE, NEXT])
run(["git", "merge-base", "--is-ancestor", NEXT, "FETCH_HEAD"])
run(["git", "diff", "--check", BASE, NEXT, "--", "app", "config", "db", "test"])
require(set(git("diff", "--name-only", BASE, NEXT).splitlines()) == ALLOWED,
        "Unexpected changed files")
require(not git("diff", "--name-only", BASE, NEXT, "--", "db"),
        "No database changes allowed")
for manifest in ("Gemfile", "Gemfile.lock", ".ruby-version", "package.json", "yarn.lock"):
    require(git("rev-parse", f"{BASE}:{manifest}") == git("rev-parse", f"{NEXT}:{manifest}"),
            "Unexpected dependency change")
require(git("rev-parse", f"{NEXT}:{MIGRATION}") == "24373e8803e34dc654145a1ec580f38ecddadcd6",
        "Contextual source migration differs")
print("EXACT_TARGET_NO_SCHEMA_OR_DEPENDENCY_CHANGE=PASS", flush=True)
def review_guard():
    require(listeners(3004) == {OLD} and OLD != SOURCE and
            Path(f"/proc/{OLD}/cwd").resolve() == ROOT.resolve() and
            Path(f"/proc/{OLD}/exe").resolve() == (RUBY / "ruby").resolve(),
            "Review process guard failed")
    source_guard()

review_guard()
require(http(3004, "/sign_in") == "200", "Review HTTP guard failed")
require(RUNTIME.is_dir() and not RUNTIME.is_symlink() and RUNTIME.stat().st_uid == os.getuid(),
        "Runtime directory guard failed")
for executable in (RUBY / "ruby", RUBY / "bundle", NODE / "npm", PG / "psql", PG / "pg_dump", PG / "pg_restore"):
    require(executable.is_file(), "Pinned executable missing")
for name in ("psql", "pg_dump", "pg_restore"):
    require("(PostgreSQL) 16." in out([str(PG / name), "--version"]), "Wrong PG client")
identity(DB)
before_versions = versions(DB)
expected_versions = sorted(re.match(r"db/migrate/([0-9]+)_", p).group(1)
    for p in git("ls-tree", "-r", "--name-only", BASE, "db/migrate").splitlines()
    if re.match(r"db/migrate/([0-9]+)_.*\.rb$", p))
require(before_versions == expected_versions and VERSION in before_versions, "Unexpected installed migration ledger")
require(query(DB, "SELECT NOT EXISTS (SELECT 1 FROM pg_database d CROSS JOIN LATERAL aclexplode(COALESCE(d.datacl,acldefault('d',d.datdba))) a WHERE d.datname=current_database() AND a.grantee=0 AND a.privilege_type='CONNECT')") == "t",
        "Review DB PUBLIC CONNECT not revoked")
env = {}
for item in Path(f"/proc/{OLD}/environ").read_bytes().split(b"\0"):
    if b"=" in item:
        key, value = item.split(b"=", 1)
        env[os.fsdecode(key)] = os.fsdecode(value)
require(env.get("RAILS_ENV") == "development" and env.get("RACK_ENV") == "development"
        and env.get("RC_LOCAL_CLIENT_REQUESTS_ENABLED") == "true"
        and env.get("RC_GROK_ENABLED") == "false" and not env.get("DATABASE_URL")
        and env.get("RC_LOCAL_DEV_DATABASE_URL") == f"postgresql://gor@localhost/{DB}?host=%2Fvar%2Frun%2Fpostgresql",
        "Review environment guard failed")
for key in list(env):
    if key.startswith("BUNDLER_ORIG_") or key.startswith("PG") or key in {
        "RUBYOPT", "RUBYLIB", "BUNDLE_BIN_PATH", "BUNDLER_VERSION", "BUNDLER_SETUP",
        "XAI_API_KEY", "RC_LOCAL_TEST_DATABASE_URL"
    }:
        env.pop(key, None)
env["PATH"] = f"{RUBY}:{NODE}:" + env.get("PATH", "")
env["BUNDLE_GEMFILE"] = str(ROOT / "Gemfile")
env["BUNDLE_FROZEN"] = "true"
env["BUNDLE_CLEAN"] = "false"
env["BUNDLE_APP_CONFIG"] = str((ROOT / Path(env.get("BUNDLE_APP_CONFIG") or ".bundle")).resolve())
work = Path(tempfile.mkdtemp(prefix="ai45_wa25_b1_update_", dir=PRIVATE))
log = work / "installation.private.log"
sql = work / "fingerprint.sql"
sql.write_text(FINGERPRINT_SQL)
def fingerprint():
    return out([str(PG / "psql"), "-X", "-Atq", "-v", "ON_ERROR_STOP=1",
                *ARGS, "-d", DB, "-f", str(sql)], env=READ_ENV)
print("PRIVATE_UPDATE_DIR:", work, flush=True)
def logged(args, label, command_env):
    print("PHASE:", label, flush=True)
    with log.open("a") as stream:
        stream.write("\n=== " + label + " ===\n")
        stream.flush()
        result = sp.run(args, env=command_env, stdout=stream, stderr=sp.STDOUT)
    require(result.returncode == 0, f"{label} failed; private log retained")
bundle = str(RUBY / "bundle")
runner = [str(RUBY / "ruby"), "bin/rails", "runner"]
def rails_guard(command_env, expected_db):
    code = """
      c = ActiveRecord::Base.connection
      abort "Wrong DB" unless Rails.env.development? &&
        c.select_value("SELECT current_database()") == ENV.fetch("RC_EXPECTED_REVIEW_DB") &&
        c.select_value("SELECT current_user") == "gor" &&
        c.select_value("SELECT inet_server_addr()").nil? &&
        c.select_value("SHOW server_version_num").to_i.between?(160000, 169999) &&
        c.select_value("SHOW port").to_s == "5432"
      abort "Wrong storage" unless Rails.application.config.active_storage.service.to_s == "local"
      abort "Wrong flags" unless ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] == "true" &&
        ENV["RC_GROK_ENABLED"] == "false" && !OwnerIntelligence::Grok.enabled?
      context = ActiveRecord::Base.connection_pool.migration_context
      abort "Pending migrations" unless (context.migrations.map(&:version) - context.get_all_versions).empty?
      abort "Wrong Rack" unless Gem.loaded_specs.fetch("rack").version.to_s == "3.2.9"
    """
    logged(runner + [code], "Exact Rails DB/schema/storage/provider/Rack guard",
           dict(command_env, RC_EXPECTED_REVIEW_DB=expected_db))
def build(command_env):
    logged([bundle, "check"], "Frozen bundle check", command_env)
    logged([str(NODE / "npm"), "run", "build"], "JS build", command_env)
    logged([str(NODE / "npm"), "run", "build:css"], "CSS build", command_env)
    require(not git("status", "--porcelain"), "Build changed tracked files")

def stop_review(pid):
    require(listeners(3004) == {pid} and pid != SOURCE and Path(f"/proc/{pid}/cwd").resolve() == ROOT.resolve(),
            "Refuse to stop unexpected process")
    os.kill(pid, signal.SIGTERM)
    for _ in range(60):
        if not listeners(3004):
            return
        time.sleep(.5)
    raise SystemExit("STOP: Review did not stop")

process = None
def start(command_env, label):
    global process
    stamp = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    logfile = RUNTIME / f"{label}-{stamp}.log"
    pidfile = RUNTIME / f"{label}-{stamp}.pid"
    require(not listeners(3004), "Review port occupied")
    with logfile.open("xb") as stream:
        process = sp.Popen([str(RUBY / "ruby"), "bin/rails", "server", "-b", "127.0.0.1",
                            "-p", "3004", "-P", str(pidfile)], cwd=ROOT, env=command_env,
                           stdin=sp.DEVNULL, stdout=stream, stderr=sp.STDOUT, start_new_session=True)
    for _ in range(60):
        require(process.poll() is None, "Review startup failed")
        if http(3004, "/") == "200":
            require(listeners(3004) == {process.pid}, "Review PID mismatch")
            return
        time.sleep(1)
    raise SystemExit("STOP: Review startup timed out")

rails_guard(env, DB)
require(query(DB, "SELECT count(*) FROM invitation_draft_sessions WHERE id=5 AND state=\'ready\';") == "1", "B1 ready draft missing")
require(query(DB, "SELECT count(*) FROM invitation_draft_revisions WHERE invitation_draft_session_id=5 AND number=1;") == "1", "B1 revision missing")
print("B1_DRAFT_AND_REVISION_PRESENT=PASS", flush=True)
before = fingerprint()
require(bool(before), "Empty fingerprint")
archive = work / "database.dump"
logged([str(PG / "pg_dump"), *ARGS, "-Fc", "-f", str(archive), DB],
       "Private current review archive", READ_ENV)
digest = sha(archive)
(work / "SHA256SUMS").write_text(digest + "  database.dump\n")
logged([str(PG / "pg_restore"), "--exit-on-error", "--file=/dev/null", str(archive)],
       "Archive full read", PG_ENV)
def data_guard():
    identity(DB)
    require(versions(DB) == before_versions and fingerprint() == before and sha(archive) == digest,
            "Current review data, schema or archive changed")
data_guard()
print("CURRENT_REVIEW_ARCHIVE_AND_FINGERPRINT=PASS", flush=True)
review_guard()
try:
    stop_review(OLD)
    source_guard()
    data_guard()
    run(["git", "checkout", "--detach", NEXT])
    rails_guard(env, DB)
    build(env)
    data_guard()
    source_guard()
    start(env, "ai45-wa25-b1")
    for path, expected_status in [
        ("/", "200"), ("/sign_in", "200"), ("/services", "200"),
        ("/workspace/invitation-composer?draft_id=2", "401"),
        ("/workspace/invitation-composer?draft_id=4", "401"),
        ("/workspace/invitation-composer?draft_id=5", "401"),
        ("/workspace/invitation-history", "401"),
        ("/workspace/invitation-drafts/2/selection_checkpoint", "401"),
        ("/workspace/invitation-drafts/2/task_plan_page.html", "401"),
        ("/workspace/invitation-drafts/2/task_plan_result?entry_id=0", "401"),
        ("/workspace/library", "404"), ("/workspace/activity", "404"),
        ("/workspace/notifications", "404"), ("/workspace/badges?participant=0&saved_tasks=1", "404")
    ]:
        status = http(3004, path)
        print(f"{path}: HTTP {status}")
        require(status == expected_status, "Unexpected HTTP status")
    data_guard()
    source_guard()
    require(git("rev-parse", "HEAD") == NEXT and not git("status", "--porcelain"),
            "Final checkout mismatch")
    print("REVIEW_PID:", process.pid)
    print("ACTIVE_REVIEW_DB_UNCHANGED=PASS")
    print("ALL_TABLE_FINGERPRINTS_AND_SCHEMA_UNCHANGED=PASS")
    print("SOURCE_SERVER_PRESERVED=PASS")
    print("AI45_WA25_B1_UPDATE=PASS")
except (Exception, SystemExit, KeyboardInterrupt):
    try:
        source_guard()
        data_guard()
        if process is not None and process.poll() is None:
            if listeners(3004) == {process.pid}:
                stop_review(process.pid)
            elif not listeners(3004):
                process.terminate()
                process.wait(timeout=30)
            else:
                raise SystemExit("Unexpected listener")
        require(not listeners(3004) and git("rev-parse", "HEAD") in {BASE, NEXT}
                and not git("status", "--porcelain"), "Rollback guard failed")
        run(["git", "checkout", "--detach", BASE])
        rails_guard(env, DB)
        build(env)
        data_guard()
        start(env, "ai45-wa25-b1-rollback")
        print("OLD_REVIEW_RESTARTED_PID:", process.pid)
    except (Exception, SystemExit, KeyboardInterrupt):
        print("STOP: no automatic rollback; preserve current data and private logs.")
    raise
