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
BASE = "e2958a95c3a5330712b69c56e27b993cda6b4ef3"
NEXT = "5082b7c990d08610f4861404183d74af4c28c467"
MIGRATION = "db/migrate/20261205130000_bind_invitation_draft_revision_to_delivery.rb"
VERSION = "20261205130000"
DB = "rc_ai44_rehearsal_20261205124738_6e78b495"
PG = Path("/usr/lib/postgresql/16/bin")
RUBY = HOME / ".asdf/installs/ruby/3.4.13/bin"
NODE = HOME / ".asdf/installs/nodejs/22.23.4/bin"
OLD = 2844297
SOURCE = 20484
ARGS = ["-h", "/var/run/postgresql", "-p", "5432", "-U", "gor", "-w"]
PG_ENV = {"HOME": str(HOME), "PATH": "/usr/bin:/bin"}
READ_ENV = dict(PG_ENV, PGOPTIONS="-c default_transaction_read_only=on")
ALLOWED = {
    "app/javascript/controllers/wa_ai_dock_controller.js",
    "app/javascript/lib/wa_turbo_confirmation.js",
    "app/views/shared/_owner_ai_launcher.html.erb",
    "docs/RAILS_CALENDAR_DELIVERY_CHECKLIST.md",
    "docs/RAILS_CALENDAR_EXECUTION_STATUS.md",
    "script/wa22_review_update.py",
    "test/controllers/owner_ai_assistant_test.rb",
    "test/system/owner_ai_launcher_browser_test.rb",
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

require(os.environ.get("RC_CONFIRM_AI45_REVIEW_UPDATE") == "YES",
        "Explicit review update confirmation required")
require(out(["id", "-un"]) == "gor", "Wrong local account")
os.chdir(ROOT)
private_dir(PRIVATE)
require(git("rev-parse", "HEAD") == BASE and not git("status", "--porcelain"),
        "Unexpected checkout or dirty worktree")
run(["git", "merge-base", "--is-ancestor", BASE, NEXT])
run(["git", "merge-base", "--is-ancestor", NEXT, "FETCH_HEAD"])
run(["git", "diff", "--check", BASE, NEXT])
require(set(git("diff", "--name-only", BASE, NEXT).splitlines()) == ALLOWED,
        "Unexpected changed files")
require(not git("diff", "--name-only", BASE, NEXT, "--", "db"),
        "No database changes allowed")
for manifest in ("Gemfile", "Gemfile.lock", ".ruby-version", "package.json", "yarn.lock"):
    require(git("rev-parse", f"{BASE}:{manifest}") == git("rev-parse", f"{NEXT}:{manifest}"),
            "Unexpected dependency change")
require(git("rev-parse", f"{NEXT}:{MIGRATION}") == "f93e13d241821a9380813a5c9160ffe4833bd1f8",
        "Binding migration differs")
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
work = Path(tempfile.mkdtemp(prefix="ai45_review_update_", dir=PRIVATE))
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
    start(env, "ai45-review")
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
    print("REVIEW_PID:", process.pid)
    print("ACTIVE_REVIEW_DB_UNCHANGED=PASS")
    print("ALL_TABLE_FINGERPRINTS_AND_SCHEMA_UNCHANGED=PASS")
    print("SOURCE_SERVER_PRESERVED=PASS")
    print("AI45_REVIEW_UPDATE=PASS")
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
        start(env, "ai45-review-rollback")
        print("OLD_REVIEW_RESTARTED_PID:", process.pid)
    except (Exception, SystemExit, KeyboardInterrupt):
        print("STOP: no automatic rollback; preserve current data and private logs.")
    raise


# Independent optional synthetic fixture, ONLY after unchanged database and
# review runtime have been proved. No send, no provider and no existing draft edit.
# A failure here does not roll back the successful code update.
if os.environ.get("RC_PREPARE_AI45B_FIXTURE") == "YES":
    require(listeners(3004) == {process.pid} and git("rev-parse", "HEAD") == NEXT,
            "Fixture runtime guard failed")
    source_guard()
    rails_guard(env, DB)
    fixture = """
      require "digest"
      raise "Wrong fixture environment" unless Rails.env.development? &&
        ActiveRecord::Base.connection.select_value("SELECT current_database()") == ENV.fetch("RC_EXPECTED_REVIEW_DB") &&
        ENV["RC_GROK_ENABLED"] == "false" && !OwnerIntelligence::Grok.enabled?
      reference = InvitationDraftSession.find(2)
      workspace = reference.workspace
      owner = workspace.owner_user
      raise "Owner scope invalid" unless owner&.role == "owner" && owner.owner_workspace.id == workspace.id
      title = "AI4.5b — СИНТЕТИЧЕСКИЙ ТЕСТ формы Rails"
      goal = "Только локальная проверка адресного приглашения, без реального заказа или оплаты."
      key = Digest::MD5.hexdigest("rails-calendar-local-ai45b-20261205-fixture-v1")
      package = { "title" => title, "blocks" => [{
        "id" => "R-1", "section" => "scope", "status" => "proposed",
        "human" => "Проверить вымышленную форму обратной связи. Это тест, не коммерческое предложение.",
        "technical" => "Проверить Rails-валидацию синтетической формы и сценарий сохранения.",
        "evidence_ids" => []
      }] }
      models = [ClientRequestInvitation, ProjectIntake, AiSpendEntry, User]
      reference_before = reference.attributes
      draft = nil
      workspace.with_lock(requires_new: true) do
        counts = models.map(&:count)
        context = InvitationDraft::Context.new(owner: owner, workspace: workspace,
          allow_private_classifications: true)
        draft = workspace.invitation_draft_sessions.find_by(creation_key: key)
        if draft
          raise "Existing fixture differs; no overwrite" unless
            draft.title == title && draft.goal == goal && draft.locale == "ru" &&
            draft.state == "ready" && draft.selection_seed.blank? &&
            draft.invitation_draft_revisions.count == 1 &&
            draft.invitation_draft_revisions.first.package == package
        else
          draft = workspace.invitation_draft_sessions.create!(creation_key: key,
            title: title, goal: goal, locale: "ru", state: "ready", selection_seed: {})
          Activity::Recorder.record_saved_task!(workspace: workspace, draft: draft, action: :created)
          InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version,
            context: context, payload: package)
        end
        preview = InvitationDraft::DeliveryPreview.call(owner: owner, draft: draft)
        raise "Fixture preview invalid" unless preview.fetch(:document_number) == 1 &&
          preview.fetch(:client_document).include?(title)
        raise "Unexpected side effect" unless counts == models.map(&:count) &&
          reference.reload.attributes == reference_before && draft.ai_spend_entries.none?
      end
      puts "AI45B_FIXTURE_ID=#{draft.id}"
      puts "AI45B_FIXTURE=PASS"
    """
    result = sp.run(runner + [fixture], env=dict(env, RC_EXPECTED_REVIEW_DB=DB),
                    capture_output=True, text=True)
    with log.open("a") as stream:
        stream.write("\n=== Synthetic fixture ===\n" + result.stdout + result.stderr)
    require(result.returncode == 0, "Code update passed; synthetic fixture stopped; private log retained")
    markers = [line for line in result.stdout.splitlines()
               if re.fullmatch(r"AI45B_FIXTURE_ID=\d+|AI45B_FIXTURE=PASS", line)]
    require(len(markers) == 2 and "AI45B_FIXTURE=PASS" in markers, "Fixture marker missing")
    source_guard()
    for marker in markers:
        print(marker)
