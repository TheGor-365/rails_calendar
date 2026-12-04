#!/usr/bin/env bash
# Read-only last-mile R1A data freshness and ephemeral storage inventory.
# Never dump, migrate, deploy, change credentials or print rows/file names.
set -euo pipefail
umask 077
fail() { printf 'STOP: %s\n' "$1" >&2; exit 2; }
[[ "${RC_CONFIRM_R1A_PREFLIGHT:-}" == YES && $# == 1 ]] || fail 'Explicit read-only confirmation and archive directory required.'
private="$HOME/.local/share/rails-calendar"
archive="$1"
[[ -d "$private" && ! -L "$private" && "$(stat -c %a "$private")" == 700 && "$(stat -c %u "$private")" == "$(id -u)" ]] || fail 'Private parent guard.'
[[ "$archive" == "$private"/r1a_production_backup_* && -d "$archive" && ! -L "$archive" && "$(realpath "$archive")" == "$archive" && "$(stat -c %a "$archive")" == 700 && "$(stat -c %u "$archive")" == "$(id -u)" ]] || fail 'Archive directory guard.'
for f in database.dump SHA256SUMS before.private restored.private; do
  [[ -f "$archive/$f" && ! -L "$archive/$f" && "$(stat -c %a "$archive/$f")" == 600 && "$(stat -c %u "$archive/$f")" == "$(id -u)" ]] || fail 'Archive file guard.'
done
cmp -s "$archive/before.private" "$archive/restored.private" || fail 'Prior restore proof mismatch.'
(cd "$archive" && sha256sum -c SHA256SUMS >/dev/null) || fail 'Archive checksum mismatch.'
echo R1A_EXISTING_ARCHIVE_CHECKSUM=PASS
command -v railway >/dev/null || fail 'Railway CLI unavailable.'
work="$(mktemp -d "$private/r1a_predeploy_XXXXXXXX")"
cat > "$work/db.sh" <<'REMOTE'
set -euo pipefail
[[ "${RAILWAY_PROJECT_ID:-}" == b36dc92b-758b-4fc1-a1c6-d489ee631c33 && "${RAILWAY_ENVIRONMENT_ID:-}" == d928c1d3-a6df-4393-81b2-4c7782a13f03 && "${RAILWAY_SERVICE_ID:-}" == 81758a74-ff54-41d4-b7bb-6ccba93eaee4 ]] || exit 2
[[ -n "${PGDATABASE:-}" && -n "${PGUSER:-}" ]] || exit 2
export PGHOST=/var/run/postgresql PGPORT=5432 PGOPTIONS='-c default_transaction_read_only=on'
unset DATABASE_URL PGSERVICE PGSERVICEFILE
ps() { psql -X -w -qAt -v ON_ERROR_STOP=1 "$@"; }
[[ "$(ps -c "SELECT current_setting('server_version_num')::int / 10000, inet_server_addr() IS NULL, current_setting('transaction_read_only');")" == '18|t|on' ]] || exit 2
[[ "$(ps -c "SELECT count(*) FROM schema_migrations;")" == 10 && "$(ps -c "SELECT to_regclass('public.ai_spend_entries') IS NULL;")" == t ]] || exit 2
printf '%s\n' R1A_CURRENT_BEGIN
ps <<'SQL'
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
printf '%s\n' R1A_CURRENT_END
REMOTE
bash -n "$work/db.sh"
railway ssh --project b36dc92b-758b-4fc1-a1c6-d489ee631c33 --environment d928c1d3-a6df-4393-81b2-4c7782a13f03 --service 81758a74-ff54-41d4-b7bb-6ccba93eaee4 -- bash -s < "$work/db.sh" > "$work/current.private" 2> "$work/db.private.log" || fail 'Production read-only DB check failed; private log retained.'
python3 - "$archive/before.private" "$work/current.private" <<'PY'
import pathlib, re, sys
a,b = [pathlib.Path(p).read_bytes().splitlines() for p in sys.argv[1:]]
start,end = b"R1A_CURRENT_BEGIN",b"R1A_CURRENT_END"
if b.count(start)!=1 or b.count(end)!=1 or b.index(start)>=b.index(end):
    raise SystemExit("STOP: incomplete source framing")
b = b[b.index(start)+1:b.index(end)]
def parse(lines):
    d={}
    for line in lines:
        if not re.fullmatch(rb"public\.[A-Za-z0-9_]+\|[0-9]+\|[0-9a-f]{32}",line):
            raise SystemExit("STOP: unexpected fingerprint format")
        name,value=line.split(b"|",1)
        if name in d: raise SystemExit("STOP: duplicate fingerprint")
        d[name]=value
    if not d: raise SystemExit("STOP: empty fingerprint")
    return d
a,b=parse(a),parse(b)
if a.keys()!=b.keys(): raise SystemExit("STOP: production table inventory changed")
changed={k for k in a if a[k]!=b[k]}
allowed={b"public.user_sessions",b"public.admin_login_windows",b"public.signup_rate_windows",b"public.client_signup_challenges"}
if not changed:
    print("R1A_ALL_PUBLIC_TABLES_MATCH_ARCHIVE=PASS")
elif changed<=allowed:
    print("R1A_BUSINESS_AND_SCHEMA_TABLES_MATCH_ARCHIVE=PASS")
    print("R1A_AUTH_TRANSIENT_TABLES_CHANGED="+",".join(sorted(k.decode() for k in changed)))
    print("R1A_FULL_ARCHIVE_EXACT_MATCH=NO")
else:
    print("R1A_CHANGED_TABLES="+",".join(sorted(k.decode() for k in changed)))
    raise SystemExit("STOP: business/schema changes since backup; fresh backup required")
PY
cat > "$work/web.sh" <<'REMOTE'
set -euo pipefail
[[ "${RAILWAY_PROJECT_ID:-}" == b36dc92b-758b-4fc1-a1c6-d489ee631c33 && "${RAILWAY_ENVIRONMENT_ID:-}" == d928c1d3-a6df-4393-81b2-4c7782a13f03 && "${RAILWAY_SERVICE_ID:-}" == ec9e157b-faf3-4f4f-991d-c9f3e3b481e7 && "${RAILWAY_GIT_COMMIT_SHA:-}" == 90d7a817651ba1bffe174d3f800d32988a664169 ]] || exit 2
# Use actual app root, not a guessed working directory.
[[ -f config/application.rb && -f config/storage.yml && -f Gemfile ]] || exit 2
for d in storage public/uploads public/system; do
  [[ ! -L "$d" ]] || { echo 'STOP: symlinked storage root'; exit 2; }
  if [[ -e "$d" ]]; then
    [[ -d "$d" ]] || exit 2
    count="$(find "$d" -mindepth 1 \( -type f ! -name .keep -o -type l -o ! -type d ! -type f \) -printf '.' | wc -c)"
    [[ "$count" == 0 ]] || { printf 'STOP: non-placeholder storage entries detected (%s)\n' "$count"; exit 2; }
  fi
done
echo R1A_KNOWN_LOCAL_MEDIA_ROOTS_EMPTY=PASS
key="${XAI_API_KEY:-}"
if [[ "${RC_GROK_ENABLED:-}" == true && "${RC_GROK_PRODUCTION_APPROVED:-}" == true && ${#key} -ge 20 ]]; then
  echo 'STOP: paid AI enabled'; exit 2
fi
echo R1A_PAID_GROK_DISABLED=PASS
REMOTE
# Avoid an unset key triggering nounset when checking its length.
bash -n "$work/web.sh"
railway ssh --project b36dc92b-758b-4fc1-a1c6-d489ee631c33 --environment d928c1d3-a6df-4393-81b2-4c7782a13f03 --service ec9e157b-faf3-4f4f-991d-c9f3e3b481e7 -- bash -s < "$work/web.sh" > "$work/web.private" 2> "$work/web.private.log" || { grep '^STOP: ' "$work/web.private" || true; fail 'Web identity/storage/flag check failed; private log retained.'; }
for marker in R1A_KNOWN_LOCAL_MEDIA_ROOTS_EMPTY=PASS R1A_PAID_GROK_DISABLED=PASS; do
  grep -qx "$marker" "$work/web.private" || fail 'Missing web check marker.'
  echo "$marker"
done
echo R1A_PREDEPLOY_READONLY_CHECK=PASS
echo R1A_PRODUCTION_WRITES=NONE
