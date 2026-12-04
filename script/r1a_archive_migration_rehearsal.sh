#!/usr/bin/env bash
# Run the exact R1A ActiveRecord migration on a private copy of the already
# verified production archive. No SSH, Rails boot, production DB or network.
set -euo pipefail
umask 077
fail() { printf 'STOP: %s\n' "$1" >&2; exit 2; }
[[ "${RC_CONFIRM_R1A_ARCHIVE_MIGRATION:-}" == YES ]] || fail 'Explicit archive-only confirmation required.'
[[ $# == 2 ]] || fail 'Supply verified private archive directory and pinned migration file.'
private="$HOME/.local/share/rails-calendar"
archive="$1"
migration="$2"
review="$HOME/rails_calendar_ai32_rehearsal_20261201"
ruby="$HOME/.asdf/installs/ruby/3.4.13/bin"
[[ -d "$private" && ! -L "$private" && "$(stat -c %a "$private")" == 700 && "$(stat -c %u "$private")" == "$(id -u)" ]] || fail 'Private parent guard.'
[[ "$archive" == "$private"/r1a_production_backup_* && -d "$archive" && ! -L "$archive" && "$(realpath "$archive")" == "$archive" && "$(stat -c %a "$archive")" == 700 && "$(stat -c %u "$archive")" == "$(id -u)" ]] || fail 'Archive directory guard.'
for file in database.dump SHA256SUMS before.private restored.private fingerprint.sql; do
  [[ -f "$archive/$file" && ! -L "$archive/$file" && "$(stat -c %a "$archive/$file")" == 600 && "$(stat -c %u "$archive/$file")" == "$(id -u)" ]] || fail 'Archive file guard.'
done
cmp -s "$archive/before.private" "$archive/restored.private" || fail 'Prior restore proof mismatch.'
(cd "$archive" && sha256sum -c SHA256SUMS >/dev/null) || fail 'Archive checksum mismatch.'
[[ "$(basename "$migration")" == 20261113213000_create_ai_spend_entries.rb && -f "$migration" && ! -L "$migration" && "$(git hash-object "$migration")" == 65b4f99f8b4121ead0e667cf04b8ec4204346cc8 ]] || fail 'Exact R1A migration blob mismatch.'
[[ "$(git -C "$review" rev-parse HEAD)" == 400230b6abdecdeaaf9527537aafdd8d63d61d4e && "$(git hash-object "$review/Gemfile.lock")" == 6f850ad2dc660da5105d8e4298d8685622c072a2 && "$(git hash-object "$review/Gemfile")" == b747c150997a26b2271b99e112ca3dc8f4ada60c ]] || fail 'Existing exact bundle guard; no local checkout changes allowed.'
[[ -x "$ruby/ruby" && -x "$ruby/bundle" ]] || fail 'Pinned Ruby/Bundler missing.'
dock() { env -u DOCKER_HOST -u DOCKER_CONTEXT docker --host unix:///var/run/docker.sock "$@"; }
dock info >/dev/null 2>&1 || fail 'Local Docker socket unavailable.'
image="$(dock image inspect --format '{{.Id}}' postgres:18)"
[[ "$image" =~ ^sha256:[0-9a-f]{64}$ ]] || fail 'Local PG18 image guard.'
work="$(mktemp -d "$private/r1a_migration_XXXXXXXX")"
mkdir -m 0700 "$work/migrations"
cp -- "$migration" "$work/migrations/"
mkdir -m 0777 "$work/socket"
chmod 0777 "$work/socket" # Traversable only through private 0700 parent; container UID must write socket.
cid=""
cleanup() {
  if [[ "$cid" =~ ^[0-9a-f]{64}$ ]]; then
    dock logs "$cid" > "$work/container.private.log" 2>&1 || true
    dock rm -f -v "$cid" >/dev/null 2>&1 || printf 'NOTICE: isolated container cleanup failed; inspect locally.\n' >&2
  fi
}
trap cleanup EXIT
cid="$(dock run --detach --pull never --network none --label rc.r1a.migration=true --mount "type=bind,src=$work/socket,dst=/r1a-socket" -e POSTGRES_HOST_AUTH_METHOD=trust -e POSTGRES_DB=r1a_restore "$image" -c listen_addresses= -c unix_socket_directories=/var/run/postgresql,/r1a-socket 2>"$work/docker.private.log")"
[[ "$cid" =~ ^[0-9a-f]{64}$ && "$(dock inspect -f '{{.HostConfig.NetworkMode}}' "$cid")" == none ]] || fail 'Container isolation guard.'
ps() { dock exec -i "$cid" psql -X -w -qAt -v ON_ERROR_STOP=1 -h /r1a-socket -U postgres -d r1a_restore "$@"; }
# Keep the standard socket for the official image's temporary init server.
# Do not accept that transient server as final readiness.
ready=false
for _ in $(seq 1 60); do
  state="$(dock inspect -f '{{.State.Status}}' "$cid" 2>/dev/null || true)"
  if [[ "$state" == exited || "$state" == dead ]]; then
    dock inspect -f 'SCRATCH_EXIT_CODE={{.State.ExitCode}} SCRATCH_OOM_KILLED={{.State.OOMKilled}}' "$cid"
    fail 'Scratch PostgreSQL exited during initialization; private container log retained.'
  fi
  [[ "$state" == running || "$state" == created ]] || fail 'Scratch container state unavailable.'
  if [[ "$(dock exec "$cid" cat /proc/1/comm 2>/dev/null || true)" == postgres &&
        -S "$work/socket/.s.PGSQL.5432" &&
        "$(ps -c "SELECT current_database(), current_setting('server_version_num')::int / 10000, inet_server_addr() IS NULL;" 2>/dev/null || true)" == 'r1a_restore|18|t' ]]; then
    ready=true
    break
  fi
  sleep 1
done
[[ "$ready" == true ]] || fail 'Scratch final socket readiness timed out; private container log retained.'
[[ "$(dock inspect -f '{{.HostConfig.NetworkMode}}' "$cid")" == none ]] || fail 'Container isolation changed.'
echo R1A_SCRATCH_FINAL_SOCKET=PASS
[[ "$(ps -c "SELECT count(*) FROM pg_tables WHERE schemaname='public';")" == 0 ]] || fail 'Scratch target not empty.'
dock exec -i "$cid" pg_restore --exit-on-error --no-owner --no-privileges -h /r1a-socket -U postgres -d r1a_restore < "$archive/database.dump" >> "$work/docker.private.log" 2>&1 || fail 'Restore into migration scratch failed; private log retained.'
ps < "$archive/fingerprint.sql" > "$work/before.private" 2>>"$work/docker.private.log"
cmp -s "$archive/before.private" "$work/before.private" || fail 'Scratch pre-migration baseline mismatch.'
cat > "$work/migrate.rb" <<'RUBY'
require "active_record"
require "pg"
abort "Wrong ActiveRecord version" unless ActiveRecord.version.to_s == "8.1.4.1"
socket, migration_dir = ARGV
abort "Invalid private socket" unless File.socket?(File.join(socket, ".s.PGSQL.5432"))
ActiveRecord::Base.establish_connection(adapter: "postgresql", host: socket, port: 5432, database: "r1a_restore", username: "postgres")
pool = ActiveRecord::Base.connection_pool
pool.with_connection do |c|
  abort "Wrong scratch database" unless c.select_value("SELECT current_database()") == "r1a_restore" &&
    c.select_value("SELECT inet_server_addr() IS NULL") == true &&
    c.select_value("SHOW server_version_num").to_i / 10_000 == 18
  versions = c.select_values("SELECT version FROM schema_migrations ORDER BY version")
  target = "20261113213000"
  abort "Unexpected base schema" unless versions.size == 10 && !versions.include?(target) &&
    c.select_value("SELECT to_regclass('public.ai_spend_entries') IS NULL") == true
  ctx = ActiveRecord::MigrationContext.new([migration_dir], pool.schema_migration, pool.internal_metadata)
  abort "Unexpected migration set" unless ctx.migrations.map(&:version) == [target.to_i]
  ctx.migrate(target.to_i)
  abort "Migration ledger differs" unless c.select_values("SELECT version FROM schema_migrations ORDER BY version") == (versions + [target]).sort
  abort "Unexpected ledger data" unless c.select_value("SELECT count(*) FROM ai_spend_entries").to_i == 0
  constraints = c.select_values("SELECT conname FROM pg_constraint WHERE conrelid='public.ai_spend_entries'::regclass")
  abort "Missing checks" unless %w[chk_ai_spend_ticks_nonnegative chk_ai_spend_status].all? { |n| constraints.include?(n) }
  abort "Missing intake FK" unless c.select_value("SELECT count(*) FROM pg_constraint WHERE conrelid='public.ai_spend_entries'::regclass AND confrelid='public.project_intakes'::regclass AND contype='f'").to_i == 1
  abort "Missing unique request digest" unless c.select_value("SELECT count(*) FROM pg_indexes WHERE schemaname='public' AND tablename='ai_spend_entries' AND indexdef LIKE 'CREATE UNIQUE INDEX% (request_digest)'").to_i == 1
end
puts "R1A_EXACT_ACTIVE_RECORD_MIGRATION=PASS"
RUBY
# Use the installed identical frozen bundle, with no inherited DB/provider credentials.
if ! (cd "$review" && env -i HOME="$HOME" PATH="$ruby:/usr/bin:/bin" BUNDLE_GEMFILE="$review/Gemfile" BUNDLE_FROZEN=true RAILS_ENV=test "$ruby/bundle" exec "$ruby/ruby" "$work/migrate.rb" "$work/socket" "$work/migrations") > "$work/migration.private.log" 2>&1; then
  fail 'Exact migration failed; private log retained, no production contact.'
fi
grep -qx R1A_EXACT_ACTIVE_RECORD_MIGRATION=PASS "$work/migration.private.log" || fail 'Migration marker missing.'
ps < "$archive/fingerprint.sql" > "$work/after.private" 2>>"$work/docker.private.log"
# Migration ledger/AR environment metadata may change; preserve all existing business rows.
grep -Ev '^public\.(schema_migrations|ar_internal_metadata|ai_spend_entries)\|' "$work/before.private" > "$work/business-before.private"
grep -Ev '^public\.(schema_migrations|ar_internal_metadata|ai_spend_entries)\|' "$work/after.private" > "$work/business-after.private"
cmp -s "$work/business-before.private" "$work/business-after.private" || fail 'Existing business-table fingerprints differ.'
(cd "$archive" && sha256sum -c SHA256SUMS >/dev/null) || fail 'Original archive checksum changed.'
echo R1A_EXACT_ACTIVE_RECORD_MIGRATION=PASS
echo R1A_EXISTING_BUSINESS_TABLES_UNCHANGED=PASS
echo R1A_ARCHIVE_MIGRATION_REHEARSAL=PASS
echo R1A_PRODUCTION_CONTACT=NONE
