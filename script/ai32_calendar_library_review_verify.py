#!/usr/bin/env python3
"""Read-only completion of the 34f1ad8 review install after smoke expectation correction."""
import hashlib
import os
import re
import subprocess as sp
import sys
from pathlib import Path

HOME = Path.home()
ROOT = HOME / "rails_calendar_ai32_rehearsal_20261201"
PRIVATE = HOME / ".local/share/rails-calendar"
NEXT = "34f1ad84ba3fde7da65be82e887bc4a60d6e80d8"
DB = "rails_calendar_ai32_20261201172708_25855"
PG = Path("/usr/lib/postgresql/16/bin")
RUBY = HOME / ".asdf/installs/ruby/3.4.13/bin"
SOURCE = 20484
VERSION = "20261203190000"
ARGS = ["-h", "/var/run/postgresql", "-p", "5432", "-U", "gor", "-w"]
PG_ENV = {k: v for k, v in os.environ.items() if not k.startswith("PG")}
PG_ENV.pop("DATABASE_URL", None)
READ_ENV = dict(PG_ENV, PGOPTIONS="-c default_transaction_read_only=on")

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


require(len(sys.argv) == 2, "Pass the exact private backup directory from the successful build attempt")
require(out(["id", "-un"]) == "gor", "Wrong local user")
os.chdir(ROOT)
require(git("rev-parse", "HEAD") == NEXT and not git("status", "--porcelain"),
        "Unexpected installed HEAD or dirty worktree")
private_dir(PRIVATE)
backup = Path(sys.argv[1])
require(backup.is_absolute() and backup.parent == PRIVATE and
        backup.name.startswith("ai32_recovery_review_"), "Wrong backup path")
private_dir(backup)
files = ("database.dump", "SHA256SUMS", "drafts-before.txt", "counts-before.txt",
         "checkpoints-before.txt", "schema-before.txt")
for name in files:
    p = backup / name
    require(p.is_file() and not p.is_symlink() and p.stat().st_uid == os.getuid()
            and p.stat().st_mode & 0o077 == 0, "Unsafe or missing backup file: " + name)
archive = backup / "database.dump"
checksum = (backup / "SHA256SUMS").read_text().strip()
require(re.fullmatch(r"[0-9a-f]{64}  database\.dump", checksum) is not None,
        "Invalid checksum manifest")
require(sha(archive) == checksum.split()[0], "Archive checksum changed")

pids = listeners(3004)
require(len(pids) == 1, "Expected one review listener")
pid = next(iter(pids))
require(pid != SOURCE and Path(f"/proc/{pid}/cwd").resolve() == ROOT.resolve()
        and Path(f"/proc/{pid}/exe").resolve() == (RUBY / "ruby").resolve(),
        "Wrong review process identity")
env = {}
for item in Path(f"/proc/{pid}/environ").read_bytes().split(b"\0"):
    if b"=" in item:
        key, value = item.split(b"=", 1)
        env[os.fsdecode(key)] = os.fsdecode(value)
require(env.get("RAILS_ENV") == "development" and env.get("RACK_ENV") == "development"
        and env.get("RC_LOCAL_CLIENT_REQUESTS_ENABLED") == "true"
        and env.get("RC_GROK_ENABLED") == "false"
        and env.get("BUNDLE_GEMFILE") == str(ROOT / "Gemfile"),
        "Review environment guard failed")
source_guard()

for path, expected in [
    ("/", "200"), ("/sign_in", "200"), ("/services", "200"),
    ("/workspace/invitation-composer?draft_id=2", "401"),
    ("/workspace/invitation-history", "401"),
    ("/workspace/invitation-drafts/2/selection_checkpoint", "401"),
    ("/workspace/library", "404"), ("/workspace/activity", "404"),
]:
    status = http(3004, path)
    print(f"{path}: HTTP {status}", flush=True)
    require(status == expected, "Unexpected HTTP status")
print("HTTP_CONTRACT=PASS", flush=True)

identity(DB)
before_versions = (backup / "schema-before.txt").read_text().splitlines()
require(VERSION in before_versions and versions(DB) == before_versions and
        query(DB, "SELECT to_regclass('public.invitation_selection_checkpoints') IS NOT NULL;") == "t",
        "Migration ledger or Recovery table changed")
before = tuple((backup / name).read_text().rstrip("\n") for name in
               ("drafts-before.txt", "counts-before.txt", "checkpoints-before.txt"))
require({"1", "2"}.issubset({line.split("|")[0] for line in before[0].splitlines()}),
        "Expected original saved draft fingerprints missing")
require(snapshot() == before, "Canonical/Recovery fingerprints or selected counts changed")
require(sha(archive) == checksum.split()[0], "Archive checksum changed during verification")
require(listeners(3004) == {pid} and Path(f"/proc/{pid}/cwd").resolve() == ROOT.resolve()
        and git("rev-parse", "HEAD") == NEXT and not git("status", "--porcelain"),
        "Review identity changed during verification")
source_guard()
print("REVIEW_PID:", pid)
print("CANONICAL_DRAFTS_RECOVERY_AND_SELECTED_COUNTS_UNCHANGED=PASS")
print("SCHEMA_AND_ARCHIVE_CHECKSUM=PASS")
print("SOURCE_SERVER_PRESERVED=PASS")
print("AI32_CALENDAR_LIBRARY_JOURNAL_LOCAL=PASS")
