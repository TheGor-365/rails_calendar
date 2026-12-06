#!/usr/bin/env python3
"""Switch only :3004 to the already verified migrated scratch copy; keep original DB."""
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
BASE = "400230b6abdecdeaaf9527537aafdd8d63d61d4e"
TESTED_RUNTIME = "eee61a4e62466189e0b4483e2a251c5e3d28d8b0"
NEXT = "f753845cae2c07afe99f0e6c821f0e15b3a21f2f"
MIGRATION = "db/migrate/20261205130000_bind_invitation_draft_revision_to_delivery.rb"
VERSION = "20261205130000"
DB = "rails_calendar_ai32_20261201172708_25855"
PG = Path("/usr/lib/postgresql/16/bin")
RUBY = HOME / ".asdf/installs/ruby/3.4.13/bin"
NODE = HOME / ".asdf/installs/nodejs/22.23.4/bin"
OLD = 2152217
SOURCE = 20484
ARGS = ["-h", "/var/run/postgresql", "-p", "5432", "-U", "gor", "-w"]
PG_ENV = {"HOME": str(HOME), "PATH": "/usr/bin:/bin"}
READ_ENV = dict(PG_ENV, PGOPTIONS="-c default_transaction_read_only=on")
ALLOWED = {
    ".github/workflows/ci.yml",
    ".github/workflows/r1b_pg18_ledger_rehearsal.yml",
    "AGENTS.md",
    "app/controllers/addressed_client_invitations_controller.rb",
    "app/controllers/client_requests_controller.rb",
    "app/controllers/owner_artifacts_controller.rb",
    "app/controllers/owner_invitation_drafts_controller.rb",
    "app/controllers/owner_invitations_controller.rb",
    "app/controllers/workspace_controller.rb",
    "app/javascript/controllers/wa_badges_controller.js",
    "app/javascript/controllers/wa_invitation_workspace_controller.js",
    "app/models/client_request_invitation.rb",
    "app/models/signup_rate_window.rb",
    "app/services/activity/saved_task_revision.rb",
    "app/services/invitation_draft/addressed_delivery.rb",
    "app/services/invitation_draft/context.rb",
    "app/services/invitation_draft/delivery_preview.rb",
    "app/services/invitation_draft/delivery_review.rb",
    "app/services/owner_ai/approved_profile_context.rb",
    "app/services/owner_ai/catalogue_context.rb",
    "app/services/owner_ai/composer.rb",
    "app/services/owner_ai/conversation_responder.rb",
    "app/services/owner_ai/task_context.rb",
    "app/services/owner_ai/task_context_review.rb",
    "app/services/owner_invitations/claim.rb",
    "app/services/owner_services/catalogue.rb",
    "app/views/client_invitations/show.html.erb",
    "app/views/client_requests/edit.html.erb",
    "app/views/owner_artifacts/index.html.erb",
    "app/views/owner_invitation_drafts/composer.html.erb",
    "app/views/owner_invitation_drafts/task_plan_page.html.erb",
    "app/views/owner_invitations/_history.html.erb",
    "app/views/owner_invitations/show.html.erb",
    "app/views/shared/_owner_ai_launcher.html.erb",
    "app/views/workspace/home.html.erb",
    "config/initializers/filter_parameter_logging.rb",
    "config/locales/en/invitation_workspace.yml",
    "config/locales/es/invitation_workspace.yml",
    "config/locales/hy/invitation_workspace.yml",
    "config/locales/owner_task_plan.yml",
    "config/locales/ru/invitation_workspace.yml",
    "config/routes.rb",
    "db/migrate/20261205130000_bind_invitation_draft_revision_to_delivery.rb",
    "docs/RAILS_CALENDAR_AI_CONTEXT_ACTIONS_CONTRACT.md",
    "docs/RAILS_CALENDAR_COMMERCIAL_FUNNEL_MASTER_PLAN_2026-11-29.md",
    "docs/RAILS_CALENDAR_CONTINUOUS_DELIVERY_MASTER_2026-11-29.md",
    "docs/RAILS_CALENDAR_DELIVERY_CHECKLIST.md",
    "docs/RAILS_CALENDAR_EXECUTION_STATUS.md",
    "docs/RAILS_CALENDAR_RELEASE_RECONCILIATION_2026-12-04.md",
    "docs/WHITE_ATLAS_UI_CONTRACT_2026-11-15.md",
    "script/ai32_mobile_banner_review_install.py",
    "script/ai32_owner_avatar_storage_audit.py",
    "script/ai44_review_binding_scratch_rehearsal.sh",
    "script/ai44_review_switch.py",
    "script/r1a_archive_migration_rehearsal.sh",
    "script/r1a_postdeploy_readonly_check.sh",
    "script/r1a_predeploy_readonly_check.sh",
    "script/r1a_production_backup_rehearsal.sh",
    "test/controllers/e2_client_invitation_test.rb",
    "test/controllers/owner_ai_assistant_test.rb",
    "test/controllers/owner_ai_conversations_test.rb",
    "test/controllers/owner_invitation_drafts_test.rb",
    "test/scripts/owner_task_plan_concurrency.rb",
    "test/scripts/r1b_pg18_ledger_rehearsal.sh",
    "test/services/invitation_draft/addressed_delivery_test.rb",
    "test/services/invitation_draft/revision_test.rb",
    "test/system/invitation_workspace_browser_test.rb",
    "test/system/owner_task_plan_test.rb",
    "test/system/saved_task_projection_refresh_test.rb",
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


FINGERPRINT_SQL = "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;\nSELECT format(\n 'SELECT %L || ''|'' || count(*) || ''|'' || md5(COALESCE(string_agg(md5((to_jsonb(t) %s)::text), '''' ORDER BY md5((to_jsonb(t) %s)::text)), '''')) FROM %I.%I t;',\n schemaname || '.' || tablename,\n CASE WHEN tablename='client_request_invitations' THEN '-''invitation_draft_revision_id''-''approved_document_digest''-''document_approved_at''' ELSE '' END,\n CASE WHEN tablename='client_request_invitations' THEN '-''invitation_draft_revision_id''-''approved_document_digest''-''document_approved_at''' ELSE '' END,\n schemaname, tablename)\nFROM pg_tables WHERE schemaname='public'\nAND tablename NOT IN ('schema_migrations','ar_internal_metadata')\nORDER BY tablename \\gexec\nCOMMIT;\n"

require(os.environ.get("RC_CONFIRM_AI44_REVIEW_SWITCH") == "YES",
        "Explicit review-only switch confirmation required")
require(out(["id", "-un"]) == "gor", "Wrong local user")
os.chdir(ROOT)
private_dir(PRIVATE)
private_dir(Path(os.environ.get("RC_AI44_REHEARSAL_DIR", "/nonexistent")))
evidence = Path(os.environ["RC_AI44_REHEARSAL_DIR"]).resolve()
require(evidence.parent == PRIVATE.resolve() and evidence.name.startswith("ai44_scratch_"),
        "Wrong rehearsal directory")
require(git("rev-parse", "HEAD") == BASE and not git("status", "--porcelain"),
        "Unexpected installed HEAD or dirty worktree")
run(["git", "merge-base", "--is-ancestor", BASE, NEXT])
run(["git", "merge-base", "--is-ancestor", NEXT, "FETCH_HEAD"])
run(["git", "diff", "--check", BASE, NEXT])
run(["git", "merge-base", "--is-ancestor", TESTED_RUNTIME, NEXT])
require(set(git("diff", "--name-only", TESTED_RUNTIME, NEXT).splitlines()) == {
    "docs/RAILS_CALENDAR_AI_CONTEXT_ACTIONS_CONTRACT.md",
    "docs/RAILS_CALENDAR_DELIVERY_CHECKLIST.md",
    "docs/RAILS_CALENDAR_EXECUTION_STATUS.md",
    "docs/RAILS_CALENDAR_RELEASE_RECONCILIATION_2026-12-04.md",
    "script/ai44_review_binding_scratch_rehearsal.sh",
    "script/ai44_review_switch.py",
}, "Runtime differs from CI-green commit")
print("CI_GREEN_RUNTIME_PARITY=PASS", flush=True)
require(set(git("diff", "--name-only", BASE, NEXT).splitlines()) == ALLOWED,
        "Unexpected changed files")
require(git("rev-parse", f"{NEXT}:{MIGRATION}") == "f93e13d241821a9380813a5c9160ffe4833bd1f8",
        "Migration differs from verified rehearsal")
require(git("diff", "--name-only", BASE, NEXT, "--", "db/migrate") == MIGRATION,
        "Unexpected migrations")
for manifest in ("Gemfile", "Gemfile.lock", ".ruby-version", "package.json", "yarn.lock"):
    require(git("rev-parse", f"{BASE}:{manifest}") == git("rev-parse", f"{NEXT}:{manifest}"),
            "Unexpected dependency change: " + manifest)
print("EXACT_TARGET_AND_DEPENDENCIES=PASS", flush=True)

def review_guard():
    require(listeners(3004) == {OLD} and OLD != SOURCE
            and Path(f"/proc/{OLD}/cwd").resolve() == ROOT.resolve()
            and Path(f"/proc/{OLD}/exe").resolve() == (RUBY / "ruby").resolve(),
            "Review process guard failed")
    source_guard()

review_guard()
require(http(3004, "/sign_in") == "200", "Review HTTP guard failed")
require(RUNTIME.is_dir() and not RUNTIME.is_symlink() and RUNTIME.stat().st_uid == os.getuid(),
        "Runtime directory guard failed")
for executable in (RUBY / "ruby", RUBY / "bundle", NODE / "npm", PG / "psql"):
    require(executable.is_file(), "Pinned executable missing")
require("(PostgreSQL) 16." in out([str(PG / "psql"), "--version"]), "Wrong PG client")
for name in ("database.dump", "SHA256SUMS", "scratch-db", "source.before", "source.final",
             "scratch.before", "scratch.after", "versions.before", "versions.final",
             "rehearsal.private.log", "fingerprint.sql"):
    path = evidence / name
    require(path.is_file() and not path.is_symlink() and path.stat().st_uid == os.getuid()
            and path.stat().st_mode & 0o077 == 0, "Untrusted evidence file: " + name)
scratch = (evidence / "scratch-db").read_text().strip()
require(re.fullmatch(r"rc_ai44_rehearsal_[0-9]{14}_[0-9a-f]{8}", scratch) and scratch != DB,
        "Wrong scratch alias")
archive = evidence / "database.dump"
digest = (evidence / "SHA256SUMS").read_text().split()[0]
require(re.fullmatch(r"[0-9a-f]{64}", digest) and sha(archive) == digest, "Archive checksum mismatch")
require("AI44_EXACT_MIGRATION=PASS" in (evidence / "rehearsal.private.log").read_text().splitlines(),
        "Exact migration proof missing")
expected = (evidence / "source.before").read_text().strip()
require(bool(expected) and all((evidence / name).read_text().strip() == expected
        for name in ("source.final", "scratch.before", "scratch.after")), "Rehearsal fingerprint mismatch")
before_versions = (evidence / "versions.before").read_text().splitlines()
expected_versions = sorted(re.match(r"db/migrate/([0-9]+)_", p).group(1)
    for p in git("ls-tree", "-r", "--name-only", BASE, "db/migrate").splitlines()
    if re.match(r"db/migrate/([0-9]+)_.*\.rb$", p))
require(before_versions == expected_versions and VERSION not in before_versions
        and (evidence / "versions.final").read_text().splitlines() == before_versions,
        "Rehearsal schema ledger differs")
after_versions = sorted(before_versions + [VERSION])
# Use the exact SQL from the pinned rehearsal, not arbitrary SQL in local files.
require((evidence / "fingerprint.sql").read_text() == FINGERPRINT_SQL, "Fingerprint SQL changed")
def fingerprint(db):
    return out([str(PG / "psql"), "-X", "-Atq", "-v", "ON_ERROR_STOP=1",
                *ARGS, "-d", db, "-f", str(evidence / "fingerprint.sql")], env=READ_ENV)

def data_guard():
    identity(DB)
    identity(scratch)
    require(versions(DB) == before_versions and versions(scratch) == after_versions,
            "Database migration ledger changed")
    require(fingerprint(DB) == expected and fingerprint(scratch) == expected,
            "Data changed since rehearsal; no switch")
    require(query(scratch, "SELECT count(*) FROM client_request_invitations WHERE invitation_draft_revision_id IS NOT NULL OR approved_document_digest IS NOT NULL OR document_approved_at IS NOT NULL") == "0",
            "Unexpected existing document binding")
    require(query(scratch, "SELECT count(*) FROM pg_constraint WHERE conrelid='public.client_request_invitations'::regclass AND conname='chk_client_invite_document_binding' AND convalidated") == "1",
            "Binding constraint missing")
    require(query(scratch, "SELECT count(*) FROM pg_constraint WHERE conrelid='public.client_request_invitations'::regclass AND confrelid='public.invitation_draft_revisions'::regclass AND contype='f' AND convalidated") == "1",
            "Revision FK missing")
    require(query(scratch, "SELECT count(*) FROM pg_index i JOIN pg_class n ON n.oid=i.indexrelid WHERE n.relname='idx_client_invite_revision_recipient' AND i.indisunique AND i.indisvalid AND i.indpred IS NOT NULL") == "1",
            "Partial unique index missing")
    require(query(scratch, "SELECT NOT EXISTS (SELECT 1 FROM pg_database d CROSS JOIN LATERAL aclexplode(COALESCE(d.datacl,acldefault('d',d.datdba))) a WHERE d.datname=current_database() AND a.grantee=0 AND a.privilege_type='CONNECT')") == "t",
            "Scratch PUBLIC CONNECT not revoked")

data_guard()
print("VERIFIED_ARCHIVE_AND_BOTH_DATABASES=PASS", flush=True)
env = {}
for item in Path(f"/proc/{OLD}/environ").read_bytes().split(b"\0"):
    if b"=" in item:
        key, value = item.split(b"=", 1)
        env[os.fsdecode(key)] = os.fsdecode(value)
require(env.get("RAILS_ENV") == "development" and env.get("RACK_ENV") == "development"
        and env.get("RC_LOCAL_CLIENT_REQUESTS_ENABLED") == "true"
        and env.get("RC_GROK_ENABLED") == "false" and not env.get("DATABASE_URL"),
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
old_env = dict(env)
new_env = dict(env, RC_LOCAL_DEV_DATABASE_URL=f"postgresql://gor@localhost/{scratch}?host=%2Fvar%2Frun%2Fpostgresql")
# Same worktree and storage root: no move/copy/delete of private files.
# Existing attachment references remain unchanged. No storage write in smoke.
work = Path(tempfile.mkdtemp(prefix="ai44_review_switch_", dir=PRIVATE))
log = work / "installation.private.log"
print("PRIVATE_SWITCH_DIR:", work, flush=True)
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

rails_guard(old_env, DB)
data_guard()
review_guard()
try:
    stop_review(OLD)
    source_guard()
    data_guard()
    run(["git", "checkout", "--detach", NEXT])
    rails_guard(new_env, scratch)
    build(new_env)
    data_guard()
    source_guard()
    start(new_env, "ai44-review")
    for path, expected_status in [
        ("/", "200"), ("/sign_in", "200"), ("/services", "200"),
        ("/workspace/invitation-composer?draft_id=2", "401"),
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
    require(sha(archive) == digest, "Archive changed")
    (work / "review-db").write_text(scratch + "\n")
    print("REVIEW_PID:", process.pid)
    print("ACTIVE_REVIEW_DB:", scratch)
    print("OLD_REVIEW_DB_PRESERVED=PASS")
    print("SOURCE_SERVER_PRESERVED=PASS")
    print("AI44_REVIEW_SWITCH=PASS")
except (Exception, SystemExit, KeyboardInterrupt):
    # Revert only if BOTH copies still match the rehearsal. No database restore,
    # down migration, deletion, or loss of newly committed user changes.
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
        data_guard()
        run(["git", "checkout", "--detach", BASE])
        rails_guard(old_env, DB)
        build(old_env)
        start(old_env, "ai44-review-rollback")
        print("OLD_REVIEW_RESTARTED_PID:", process.pid)
    except (Exception, SystemExit, KeyboardInterrupt):
        print("STOP: no automatic rollback; preserve both databases and private logs.")
    raise
