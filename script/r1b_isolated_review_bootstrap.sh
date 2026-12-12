#!/usr/bin/env bash
# Fresh fictional R1B review only. Never restore, migrate, stop or edit B1/production.
set -euo pipefail
umask 077
target=9fc18c5b8cf8a7afcacf62069bda5ed5baa0b6a2
source_sha=9ad84140d1bccf2808e653a10ab51e8a5dbd4405
source="$HOME/rails_calendar_ai32_rehearsal_20261201"
donor="$HOME/rails_calendar_c25a_ia_review_20261123"
donor_sha=0307d924888bf41518c522959734a6f5a63ffa3c
cache="$donor/node_modules"
private="$HOME/.local/share/rails-calendar"
ruby="$HOME/.asdf/installs/ruby/3.4.13/bin"
node="$HOME/.asdf/installs/nodejs/22.23.4/bin"
pg=/usr/lib/postgresql/16/bin
port=3014
stop() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
[[ $(id -un) == gor && "$EUID" != 0 ]] || stop "Unexpected local user"
[[ "$RC_CONFIRM_R1B_ISOLATED_REVIEW" == YES && "$RC_VERIFIED_CI_SHA" == "$target" ]] || stop "Exact CI/operation confirmation required"
[[ -d "$private" && ! -L "$private" && -O "$private" ]] || stop "Private evidence parent unavailable"
[[ $(git -C "$source" rev-parse HEAD) == "$source_sha" ]] || stop "B1 checkout drift"
for f in "$ruby/ruby" "$ruby/bundle" "$node/npm" "$pg/psql" "$pg/createdb"; do
  [[ -x "$f" ]] || stop "Required runtime unavailable: $f"
done
# The observed B1 symlink is intentional. Only its exact audited donor may supply a copy.
donor_guard() {
  [[ -d "$donor" && ! -L "$donor" && -O "$donor" ]] || stop "Donor checkout unavailable"
  [[ $(git -C "$donor" rev-parse HEAD) == "$donor_sha" ]] || stop "Donor checkout drift"
  [[ -d "$cache" && ! -L "$cache" && -O "$cache" ]] || stop "Donor cache unavailable"
  [[ -L "$source/node_modules" && $(realpath -e "$source/node_modules") == "$cache" ]] || stop "B1 dependency link drift"
  for f in package.json yarn.lock; do
    cmp -s "$source/$f" "$donor/$f" || stop "Donor manifest mismatch: $f"
  done
}
donor_guard
[[ $("$ruby/ruby" -e 'print RUBY_VERSION') == 3.4.13 ]] || stop "Ruby version"
[[ $("$pg/psql" --version) == *' 16.'* ]] || stop "PG16 client"
listeners() { ss -H -ltnp "sport = :$1"; }
http() { curl -q --noproxy '*' --connect-timeout 3 --max-time 8 -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$1$2" || true; }
source_guard() {
  [[ $(listeners 3003) == *pid=20484,* && $(listeners 3004) == *pid=3887721,* ]] || stop "Existing listener changed"
  [[ $(git -C "$source" rev-parse HEAD) == "$source_sha" ]] || stop "B1 checkout changed"
  [[ $(http 3003 /sign_in) == 200 && $(http 3004 /sign_in) == 200 ]] || stop "B1 source/review health drift"
  donor_guard
}
source_guard
[[ -z $(listeners "$port") ]] || stop "Chosen isolated port occupied; no process stopped"
# Do not allocate a second environment over an unresolved prior attempt.
shopt -s nullglob
previous=("$private"/r1b_review_*)
(( ${#previous[@]} == 0 )) || stop "Previous R1B attempt exists; inspect before retry"
# Estimate clone/cache allocation and leave at least 2 GiB working headroom.
available=$(df -B1 --output=avail "$private" | tail -n 1)
repo_bytes=$(du -s -B1 "$source/.git" | cut -f1)
cache_bytes=$(du -s -B1 "$cache" | cut -f1)
(( available >= repo_bytes + cache_bytes + 2147483648 )) || stop "Insufficient space for independent review"
work=$(mktemp -d "$private/r1b_review_XXXXXXXX")
printf 'PRIVATE_R1B_DIR: %s\n' "$work"
app="$work/app"
log="$work/bootstrap.private.log"
db="rc_r1b_review_$(date -u +%Y%m%d%H%M%S)_$(/usr/bin/openssl rand -hex 4)"
[[ "$db" =~ ^rc_r1b_review_[0-9]{14}_[0-9a-f]{8}$ ]] || stop "Database alias guard"
printf '%s\n' "$db" > "$work/database"
phase() { printf 'PHASE: %s\n' "$1"; }
trap 'printf "STOP: bootstrap failed; private evidence retained at %s (no existing server/database cleanup)\n" "$work" >&2' ERR
phase "Independent pinned checkout"
git clone --no-hardlinks --no-checkout "$source" "$app" >>"$log" 2>&1
git -C "$app" remote set-url origin https://github.com/TheGor-365/rails_calendar.git
git -C "$app" fetch --no-tags origin "$target" >>"$log" 2>&1
git -C "$app" checkout --detach "$target" >>"$log" 2>&1
[[ $(git -C "$app" rev-parse HEAD) == "$target" ]] || stop "Wrong checkout"
for f in Gemfile Gemfile.lock .ruby-version package.json yarn.lock; do
  [[ $(git -C "$app" rev-parse "HEAD:$f") == $(git -C "$source" rev-parse "HEAD:$f") ]] || stop "Dependency manifest mismatch: $f"
  cmp -s "$source/$f" "$app/$f" || stop "Dependency working-file mismatch: $f"
done
# Independent copy, no symlink to live dependency directory or shared writable files.
donor_guard
[[ ! -e "$app/node_modules" && ! -L "$app/node_modules" ]] || stop "Unexpected existing dependency directory"
cp -a "$cache" "$app/node_modules"
[[ -d "$app/node_modules" && ! -L "$app/node_modules" ]] || stop "Dependency directory symlink"
python3 - "$cache" "$app/node_modules" <<'PY'
import os, sys
from pathlib import Path
def fail(error):
    raise error
for argument in sys.argv[1:]:
    root = Path(argument).resolve(strict=True)
    for directory, dirs, files in os.walk(root, followlinks=False, onerror=fail):
        for name in dirs + files:
            p = Path(directory) / name
            if p.is_symlink() and (not p.exists() or not p.resolve(strict=True).is_relative_to(root)):
                raise SystemExit("STOP: broken/external dependency symlink")
PY
donor_guard
printf 'R1B_INDEPENDENT_DEPENDENCY_COPY=PASS\n'
printf 'R1B_PINNED_CHECKOUT_AND_MANIFESTS=PASS\n'
phase "Fresh empty local PG16 database"
pgcmd() { env -i HOME="$HOME" PATH=/usr/bin:/bin "$@"; }
args=(-h /var/run/postgresql -p 5432 -U gor -w)
query() { pgcmd "$pg/psql" -X -At -v ON_ERROR_STOP=1 "${args[@]}" -d "$db" -c "$1"; }
[[ $(pgcmd "$pg/psql" -X -At "${args[@]}" -d postgres -c "SELECT current_setting('server_version_num')::int / 10000") == 16 ]] || stop "PG16 server guard"
pgcmd "$pg/createdb" "${args[@]}" --template=template0 "$db" >>"$log" 2>&1
query "REVOKE CONNECT ON DATABASE \"$db\" FROM PUBLIC" >>"$log" 2>&1
[[ $(query "SELECT current_database() || '|' || current_user") == "$db|gor" ]] || stop "DB identity"
[[ $(query "SELECT count(*) FROM pg_tables WHERE schemaname='public'") == 0 ]] || stop "New DB not empty"
# No inherited DATABASE_URL, credentials, provider keys or legacy admin entitlement.
secret=$(/usr/bin/openssl rand -hex 64)
password=$(/usr/bin/openssl rand -hex 24)
printf '%s\n' "$secret" > "$work/secret-key-base"
printf '%s\n' "$password" > "$work/owner-password"
unset password
email=r1b-review-owner@example.test
printf '%s\n' "$email" > "$work/owner-email"
cd "$app"
mkdir -p tmp/pids storage
appenv=(env -i "HOME=$HOME" "USER=gor" "LOGNAME=gor" "PATH=$ruby:$node:/usr/local/bin:/usr/bin:/bin"
 "RAILS_ENV=development" "RACK_ENV=development" "BUNDLE_GEMFILE=$app/Gemfile" "BUNDLE_FROZEN=true" "BUNDLE_CLEAN=false"
 "RC_LOCAL_DEV_DATABASE_URL=postgresql://gor@localhost/$db?host=%2Fvar%2Frun%2Fpostgresql"
 "RC_R1B_SCOPED_OWNER_MODE=true" "RC_GROK_ENABLED=false" "RC_INTAKE_PUBLIC_DEMO=false" "RAILS_CALENDAR_PUBLIC_DEMO_MODE=false"
 "RC_LOCAL_CLIENT_REQUESTS_ENABLED=false" "RC_LOCAL_OWNER_SIGNUP=false" "SECRET_KEY_BASE=$secret" "PORT=$port"
 "RC_EXPECTED_REVIEW_DB=$db" "RC_REVIEW_PASSWORD_FILE=$work/owner-password")
unset secret
phase "Frozen bundle and exact isolated migration ledger"
"${appenv[@]}" "$ruby/bundle" check >>"$log" 2>&1
"${appenv[@]}" "$ruby/ruby" bin/rails runner 'abort "wrong target" unless Rails.env.development? && ActiveRecord::Base.connection.select_value("SELECT current_database()") == ENV.fetch("RC_EXPECTED_REVIEW_DB") && ENV["RC_R1B_SCOPED_OWNER_MODE"] == "true" && ENV["RC_GROK_ENABLED"] == "false" && !ENV["DATABASE_URL"] && !ENV["RC_LEGACY_OWNER_ADMIN_ID"]' >>"$log" 2>&1
"${appenv[@]}" "$ruby/ruby" bin/rails db:migrate >>"$log" 2>&1
find db/migrate -maxdepth 1 -type f -name '*.rb' -printf '%f\n' | cut -d_ -f1 | sort > "$work/expected-ledger"
query "SELECT version FROM schema_migrations ORDER BY version" > "$work/actual-ledger"
cmp -s "$work/expected-ledger" "$work/actual-ledger" || stop "Exact migration ledger mismatch"
[[ $(query "SELECT NOT EXISTS (SELECT 1 FROM pg_database d CROSS JOIN LATERAL aclexplode(COALESCE(d.datacl,acldefault('d',d.datdba))) a WHERE d.datname=current_database() AND a.grantee=0 AND a.privilege_type='CONNECT')") == t ]] || stop "PUBLIC CONNECT not revoked"
"${appenv[@]}" "$ruby/ruby" bin/rails runner '
abort "wrong target" unless Rails.env.development? && ActiveRecord::Base.connection.select_value("SELECT current_database()") == ENV.fetch("RC_EXPECTED_REVIEW_DB")
abort "wrong storage" unless Rails.application.config.active_storage.service.to_s == "local"
abort "wrong Rack" unless Gem.loaded_specs.fetch("rack").version == Gem::Version.new("3.2.9")
abort "unexpected data" unless User.count.zero? && ProfessionalProfile.count.zero? && AiSpendEntry.count.zero?
User.create!(role: "owner", email: "r1b-review-owner@example.test", password: File.read(ENV.fetch("RC_REVIEW_PASSWORD_FILE")).strip)
abort "unexpected seed" unless User.count == 1 && ProfessionalProfile.count.zero? && AiSpendEntry.count.zero?
' >>"$log" 2>&1
printf 'R1B_FRESH_DB_EXACT_LEDGER_AND_FICTIONAL_OWNER=PASS\n'
phase "Build exact local assets"
"${appenv[@]}" "$node/npm" run build >>"$log" 2>&1
"${appenv[@]}" "$node/npm" run build:css >>"$log" 2>&1
source_guard
[[ -z $(listeners "$port") ]] || stop "Isolated port occupied"
phase "Start loopback-only R1B review"
nohup "${appenv[@]}" "$ruby/ruby" bin/rails server -b 127.0.0.1 -p "$port" -P "$work/server.pid" >"$work/server.private.log" 2>&1 </dev/null &
pid=$!
printf '%s\n' "$pid" > "$work/launch-pid"
for ((n=0;n<60;n++)); do
  [[ $(http "$port" /sign_in) == 200 ]] && break
  kill -0 "$pid" 2>/dev/null || stop "New isolated process stopped; private log retained"
  sleep 1
done
[[ $(listeners "$port") == *127.0.0.1:3014* && $(listeners "$port") == *pid="$pid",* ]] || stop "New listener identity"
[[ $(readlink -f "/proc/$pid/cwd") == "$app" ]] || stop "New process checkout identity"
for item in '/sign_in:200' '/services:200' '/workspace:302' '/workspace/setup.html:401' '/workspace/setup/review:401'; do
  url=${item%:*}; expected=${item##*:}; actual=$(http "$port" "$url")
  [[ "$actual" == "$expected" ]] || stop "HTTP mismatch $url: $actual expected $expected"
  printf '%s: HTTP %s\n' "$url" "$actual"
done
source_guard
printf 'R1B_REVIEW_PID: %s\nR1B_REVIEW_DB: %s\nR1B_REVIEW_URL: http://127.0.0.1:3014/workspace\n' "$pid" "$db"
printf 'R1B_SOURCE_3003_3004_PRESERVED=PASS\nR1B_ISOLATED_REVIEW_BOOTSTRAP=PASS\n'
printf 'Credentials are in private owner-email / owner-password files. Do not paste passwords or private logs into chat.\n'
