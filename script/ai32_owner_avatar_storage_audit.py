#!/usr/bin/env python3
"""Read-only check of the reported private owner-avatar 404 in the local review.
Never print blob keys, filenames, checksums, user identities or file contents.
No Rails boot, storage mutation, database write, network request or server restart.
"""
import base64
import hashlib
import os
import re
import subprocess as sp
from pathlib import Path

ROOT = Path.home() / "rails_calendar_ai32_rehearsal_20261201"
SOURCE_ROOT = Path.home() / "rails_calendar_c25a_ia_review_20261123"
SHA = "400230b6abdecdeaaf9527537aafdd8d63d61d4e"
DB = "rails_calendar_ai32_20261201172708_25855"
PSQL = "/usr/lib/postgresql/16/bin/psql"

def require(ok, reason):
    if not ok:
        raise SystemExit("STOP: " + reason)

def run(args, **kwargs):
    result = sp.run(args, capture_output=True, text=True, **kwargs)
    require(result.returncode == 0, "Read-only command failed")
    return result.stdout.strip()

def listener(port):
    return set(re.findall(r"pid=(\d+)", run(["ss", "-ltnp", "sport", "=", ":" + str(port)])))

def inspect(root, key, size, checksum):
    if not root.is_dir() or root.is_symlink():
        return "ROOT_UNAVAILABLE"
    path = root / key[:2] / key[2:4] / key
    if not path.resolve().is_relative_to(root.resolve()) or any(
        p.is_symlink() for p in (path, path.parent, path.parent.parent)
    ):
        return "UNSAFE_PATH"
    if not path.is_file():
        return "MISSING"
    if path.stat().st_size != size:
        return "SIZE_MISMATCH"
    with path.open("rb") as stream:
        digest = base64.b64encode(hashlib.file_digest(stream, "md5").digest()).decode()
    return "MATCH" if digest == checksum else "CHECKSUM_MISMATCH"

require(run(["id", "-un"]) == "gor", "Wrong local user")
require(run(["git", "-C", str(ROOT), "rev-parse", "HEAD"]) == SHA, "Review SHA changed")
require(listener(3004) == {"2152217"} and listener(3003) == {"20484"}, "Listener identity changed")
require(Path("/proc/2152217/cwd").resolve() == ROOT.resolve()
        and Path("/proc/20484/cwd").resolve() == SOURCE_ROOT.resolve(), "Worktree identity changed")
for root in (ROOT, SOURCE_ROOT):
    cfg = root / "config/storage.yml"
    require(cfg.is_file() and not cfg.is_symlink() and re.search(
        r'(?m)^local:\s*\n[ \t]+service: Disk\s*\n[ \t]+root: <%= Rails\.root\.join\("storage"\) %>\s*$', cfg.read_text()
    ), "Local Disk configuration differs")
env = {k: v for k, v in os.environ.items() if not k.startswith("PG") and k != "DATABASE_URL"}
env["PGOPTIONS"] = "-c default_transaction_read_only=on"
def query(sql):
    return run([PSQL, "-X", "-At", "-v", "ON_ERROR_STOP=1", "-h", "/var/run/postgresql",
                "-p", "5432", "-U", "gor", "-w", "-d", DB, "-c", sql], env=env)

require(query("SELECT current_database(), current_user, current_setting('server_version_num')::int / 10000, inet_server_addr() IS NULL, current_setting('transaction_read_only');") == DB + "|gor|16|t|on", "DB identity")
row = query("""SELECT b.key, b.byte_size, b.checksum, b.service_name
FROM active_storage_attachments a
JOIN active_storage_blobs b ON b.id = a.blob_id
JOIN users u ON u.id = a.record_id
WHERE a.id = 12 AND a.name = 'owner_avatars' AND a.record_type = 'User'
AND u.role = 'owner' AND b.content_type IN ('image/jpeg','image/png','image/webp');""")
if not row:
    print("AVATAR_METADATA=ABSENT_OR_NOT_OWNER_IMAGE")
    raise SystemExit(0)
parts = row.split("|")
require(len(parts) == 4, "Unexpected avatar metadata")
key, size, checksum, service = parts
require(service == "local" and re.fullmatch(r"[a-zA-Z0-9]{20,128}", key)
        and size.isdigit() and 0 < int(size) <= 3 * 1024 * 1024
        and re.fullmatch(r"[A-Za-z0-9+/]{22}==", checksum), "Unexpected blob contract")
print("AVATAR_METADATA=PASS")
print("REVIEW_STORAGE=" + inspect(ROOT / "storage", key, int(size), checksum))
print("SOURCE_STORAGE=" + inspect(SOURCE_ROOT / "storage", key, int(size), checksum))
print("AVATAR_STORAGE_AUDIT=PASS")
print("DB_AND_STORAGE_WRITES=NONE")
