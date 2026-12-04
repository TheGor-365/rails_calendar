#!/usr/bin/env bash
# R1A: stream a private read-only production logical archive over existing SSH,
# then rehearse restore exclusively in a disposable local PG18 container.
# No cloud resource/config change, migration, application boot or secret output.
set -euo pipefail
umask 077
fail() { printf 'STOP: %s\n' "$1" >&2; exit 2; }
[[ "${RC_CONFIRM_R1A_PRIVATE_BACKUP:-}" == YES ]] || fail 'Explicit backup/rehearsal confirmation required.'
[[ $# -eq 0 ]] || fail 'No positional arguments.'
command -v railway >/dev/null || fail 'Railway CLI unavailable; use existing account SSH setup first.'
command -v python3 >/dev/null || fail 'Python 3 required.'
command -v sha256sum >/dev/null || fail 'sha256sum required.'
[[ -d "$HOME/.local/share/rails-calendar" && ! -L "$HOME/.local/share/rails-calendar" ]] || fail 'Existing private directory required.'
private="$HOME/.local/share/rails-calendar"
[[ "$(stat -c %a "$private")" == 700 && "$(stat -c %u "$private")" == "$(id -u)" ]] || fail 'Private directory must be owned by you and mode 0700.'
# Do not use a remote Docker context or an existing database/container.
dock() { env -u DOCKER_HOST -u DOCKER_CONTEXT docker --host unix:///var/run/docker.sock "$@"; }
command -v docker >/dev/null || fail 'Local Docker required for isolated PG18 restore.'
dock info >/dev/null 2>&1 || fail 'Local Docker socket unavailable.'
dock image inspect postgres:18 >/dev/null 2>&1 || fail 'Local postgres:18 image missing; obtain official image locally first (no cloud service).'
image="$(dock image inspect --format '{{.Id}}' postgres:18)"
[[ "$image" =~ ^sha256:[0-9a-f]{64}$ ]] || fail 'Unexpected local PG18 image identity.'
dir="$(mktemp -d "$private/r1a_production_backup_XXXXXXXX")"
printf 'PRIVATE_ARCHIVE_DIRECTORY=%s\n' "$dir"
cat > "$dir/fingerprint.sql" <<'SQL'
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET LOCAL TIME ZONE 'UTC';
SET LOCAL DateStyle = 'ISO, YMD';
SELECT format('SELECT %L, count(*), md5(coalesce(string_agg(md5(row_to_json(t)::text), '''' ORDER BY md5(row_to_json(t)::text)), '''')) FROM %I.%I t;', n.nspname || '.' || c.relname, n.nspname, c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='public' AND c.relkind IN ('r','p')
ORDER BY n.nspname,c.relname
\gexec
COMMIT;
SQL
{
cat <<'REMOTE'
set -euo pipefail
[[ "${RAILWAY_PROJECT_ID:-}" == b36dc92b-758b-4fc1-a1c6-d489ee631c33 &&
   "${RAILWAY_ENVIRONMENT_ID:-}" == d928c1d3-a6df-4393-81b2-4c7782a13f03 &&
   "${RAILWAY_SERVICE_ID:-}" == 81758a74-ff54-41d4-b7bb-6ccba93eaee4 ]] || { echo 'Source Railway identity mismatch' >&2; exit 2; }
[[ -n "${PGDATABASE:-}" && -n "${PGUSER:-}" ]] || exit 2
export PGHOST=/var/run/postgresql PGPORT=5432
export PGOPTIONS='-c default_transaction_read_only=on'
unset DATABASE_URL PGSERVICE PGSERVICEFILE
ps() { psql -X -w -qAt -v ON_ERROR_STOP=1 "$@"; }
[[ "$(ps -c "SELECT current_setting('server_version_num')::int / 10000, inet_server_addr() IS NULL, current_setting('transaction_read_only');")" == '18|t|on' ]] || exit 2
[[ "$(ps -c 'SELECT count(*) FROM schema_migrations;')" == 10 &&
   "$(ps -c "SELECT to_regclass('public.ai_spend_entries') IS NULL;")" == t ]] || { echo 'Source schema no longer matches R1A base' >&2; exit 2; }
pg_dump --version | grep -Eq 'PostgreSQL\) 18\.'
fingerprint() {
ps <<'SQL'
REMOTE
cat "$dir/fingerprint.sql"
cat <<'REMOTE'
SQL
}
printf '%s\n' R1A_BEFORE_BEGIN
fingerprint
printf '%s\n' R1A_BEFORE_END R1A_ARCHIVE_BEGIN
pg_dump --no-password --format=custom | base64
printf '%s\n' R1A_ARCHIVE_END R1A_AFTER_BEGIN
fingerprint
printf '%s\n' R1A_AFTER_END
REMOTE
} > "$dir/source.sh"
bash -n "$dir/source.sh" || fail 'Generated source script syntax failed.'
# Exact IDs, existing SSH only; no TCP proxy or connection URL printed.
if ! railway ssh --project b36dc92b-758b-4fc1-a1c6-d489ee631c33 --environment d928c1d3-a6df-4393-81b2-4c7782a13f03 --service 81758a74-ff54-41d4-b7bb-6ccba93eaee4 -- bash -s < "$dir/source.sh" > "$dir/transport.private" 2> "$dir/ssh.private.log"; then
  fail 'SSH/dump failed; private logs retained; do not paste logs or credentials.'
fi
python3 - "$dir" <<'PY'
import base64, hashlib, pathlib, re, sys
d = pathlib.Path(sys.argv[1])
lines = (d / "transport.private").read_bytes().splitlines()
def section(a,b):
    a,b = a.encode(),b.encode()
    if lines.count(a)!=1 or lines.count(b)!=1: raise SystemExit("STOP: incomplete SSH framing")
    i,j = lines.index(a),lines.index(b)
    if i>=j: raise SystemExit("STOP: invalid SSH framing")
    return lines[i+1:j]
archive = base64.b64decode(b"".join(section("R1A_ARCHIVE_BEGIN","R1A_ARCHIVE_END")),validate=True)
if not archive.startswith(b"PGDMP"): raise SystemExit("STOP: invalid archive")
(d/"database.dump").write_bytes(archive)
(d/"SHA256SUMS").write_text(hashlib.sha256(archive).hexdigest()+"  database.dump\n")
before=section("R1A_BEFORE_BEGIN","R1A_BEFORE_END")
after=section("R1A_AFTER_BEGIN","R1A_AFTER_END")
pattern=rb"public\.[A-Za-z0-9_]+\|[0-9]+\|[0-9a-f]{32}"
if not before or not all(re.fullmatch(pattern,l) for l in before+after):
    raise SystemExit("STOP: unexpected fingerprint format; private archive retained")
(d/"before.private").write_bytes(b"\n".join(before)+b"\n")
(d/"after.private").write_bytes(b"\n".join(after)+b"\n")
if before!=after: raise SystemExit("STOP: source changed during dump; private archive retained, equality not proven")
(d/"transport.private").unlink()
print("R1A_PRIVATE_ARCHIVE_AND_STABLE_SOURCE=PASS")
PY
(cd "$dir" && sha256sum -c SHA256SUMS >/dev/null) || fail 'Archive checksum mismatch.'
# No published ports, no host volumes, no external network, no app env.
cid=""
cleanup() { if [[ -n "$cid" ]]; then dock rm -f -v "$cid" >/dev/null 2>&1 || printf 'NOTICE: isolated container cleanup failed; inspect Docker locally.\n' >&2; fi; }
trap cleanup EXIT
cid="$(dock run --detach --rm --pull never --network none --label rc.r1a.rehearsal=true -e POSTGRES_HOST_AUTH_METHOD=trust -e POSTGRES_DB=r1a_restore "$image" 2>"$dir/docker.private.log")"
[[ "$cid" =~ ^[0-9a-f]{64}$ ]] || fail 'Unexpected disposable container ID.'
[[ "$(dock inspect -f '{{.HostConfig.NetworkMode}}' "$cid")" == none ]] || fail 'Restore network guard failed.'
for _ in $(seq 1 60); do
  if dock exec "$cid" pg_isready -U postgres -d r1a_restore >/dev/null 2>&1 &&
     dock exec "$cid" psql -XAt -U postgres -d r1a_restore -c "SELECT current_database(), current_setting('server_version_num')::int / 10000, inet_server_addr() IS NULL;" 2>/dev/null | grep -qx 'r1a_restore|18|t'; then break; fi
  sleep 1
done
[[ "$(dock exec "$cid" psql -XAt -U postgres -d r1a_restore -c "SELECT current_database(), current_setting('server_version_num')::int / 10000, inet_server_addr() IS NULL;")" == 'r1a_restore|18|t' ]] || fail 'Restore DB identity failed.'
[[ "$(dock exec "$cid" psql -XAt -U postgres -d r1a_restore -c "SELECT count(*) FROM pg_tables WHERE schemaname='public';")" == 0 ]] || fail 'Restore target not empty.'
dock exec -i "$cid" pg_restore --list < "$dir/database.dump" > "$dir/archive-toc.private" 2>>"$dir/docker.private.log"
dock exec -i "$cid" pg_restore --exit-on-error --no-owner --no-privileges -U postgres -d r1a_restore < "$dir/database.dump" >> "$dir/docker.private.log" 2>&1 || fail 'Restore failed; inspect private log locally.'
dock exec -i "$cid" psql -X -w -qAt -v ON_ERROR_STOP=1 -U postgres -d r1a_restore < "$dir/fingerprint.sql" > "$dir/restored.private" 2>>"$dir/docker.private.log"
cmp -s "$dir/before.private" "$dir/restored.private" || fail 'Restored public-table fingerprints differ.'
(cd "$dir" && sha256sum -c SHA256SUMS >/dev/null) || fail 'Archive checksum changed.'
echo R1A_PG18_ISOLATED_LOGICAL_RESTORE=PASS
echo R1A_PUBLIC_TABLE_COUNTS_AND_FINGERPRINTS=PASS
echo R1A_PRODUCTION_WRITES=NONE
echo R1A_BACKUP_REHEARSAL=PASS
