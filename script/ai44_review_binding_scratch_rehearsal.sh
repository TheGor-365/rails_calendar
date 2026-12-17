#!/usr/bin/env bash
# Review-only rehearsal. Creates a new private local database; never migrates
# the installed review DB or source server. Keep the scratch and archive for evidence.
set -euo pipefail
umask 077
fail() { printf 'STOP: %s\n' "$1" >&2; exit 1; }
base=400230b6abdecdeaaf9527537aafdd8d63d61d4e
target=eee61a4e62466189e0b4483e2a251c5e3d28d8b0
version=20261205130000
migration=db/migrate/20261205130000_bind_invitation_draft_revision_to_delivery.rb
blob=f93e13d241821a9380813a5c9160ffe4833bd1f8
review="$HOME/rails_calendar_ai32_rehearsal_20261201"
private="$HOME/.local/share/rails-calendar"
db=rails_calendar_ai32_20261201172708_25855
pg=/usr/lib/postgresql/16/bin
ruby="$HOME/.asdf/installs/ruby/3.4.13/bin"
socket=/var/run/postgresql
[[ "$(id -un)" == gor ]] || fail 'Wrong local account.'
[[ "$(printenv RC_CONFIRM_AI44_SCRATCH_REHEARSAL || true)" == YES ]] || fail 'Explicit scratch-only confirmation required.'
[[ -d "$private" && ! -L "$private" && "$(stat -c %u "$private")" == "$(id -u)" && "$(stat -c %a "$private")" == 700 ]] || fail 'Private directory guard.'
[[ -S "$socket/.s.PGSQL.5432" && -x "$ruby/bundle" && -x "$ruby/ruby" ]] || fail 'Pinned local runtime missing.'
cd "$review"
[[ "$(git rev-parse HEAD)" == "$base" && -z "$(git status --porcelain)" ]] || fail 'Installed review SHA or cleanliness differs.'
git merge-base --is-ancestor "$base" "$target" || fail 'Target ancestry differs.'
[[ "$(git rev-parse "$target:$migration")" == "$blob" ]] || fail 'Exact migration differs.'
[[ "$(git diff --name-only "$base" "$target" -- db/migrate)" == "$migration" ]] || fail 'Unexpected migration delta.'
for manifest in Gemfile Gemfile.lock .ruby-version package.json yarn.lock; do
  [[ "$(git rev-parse "$base:$manifest")" == "$(git rev-parse "$target:$manifest")" ]] || fail "Dependency change: $manifest"
done
for cmd in psql pg_dump pg_restore createdb; do
  [[ -x "$pg/$cmd" && "$("$pg/$cmd" --version)" == *"(PostgreSQL) 16."* ]] || fail 'Wrong PG16 client.'
done
# No inherited PG service, connection URL, provider key or Bundler credentials.
ps() {
  local name="$1"; shift
  env -i HOME="$HOME" PATH=/usr/bin:/bin PGOPTIONS='-c default_transaction_read_only=on' \
    "$pg/psql" -X -At -w -v ON_ERROR_STOP=1 -h "$socket" -p 5432 -U gor -d "$name" "$@"
}
identity() {
  [[ "$(ps "$1" -c "SELECT current_database() = '$1' AND current_user = 'gor' AND inet_server_addr() IS NULL AND current_setting('server_version_num')::int / 10000 = 16")" == t ]] || fail 'Local DB identity mismatch.'
}
identity "$db"
work="$(mktemp -d "$private/ai44_scratch_XXXXXXXX")"
log="$work/rehearsal.private.log"
printf 'PRIVATE_REHEARSAL_DIR: %s\n' "$work"
mkdir -m 700 "$work/migrations"
git show "$target:$migration" > "$work/migrations/$(basename "$migration")"
[[ "$(git hash-object "$work/migrations/$(basename "$migration")")" == "$blob" ]] || fail 'Extracted migration hash mismatch.'
ps "$db" -c 'SELECT version FROM schema_migrations ORDER BY version' > "$work/versions.before"
git ls-tree -r --name-only "$base" db/migrate | sed -n 's|^db/migrate/\([0-9][0-9]*\)_.*\.rb$|\1|p' | sort > "$work/versions.expected"
cmp -s "$work/versions.before" "$work/versions.expected" || fail 'Installed migration ledger differs from exact base.'
[[ "$(ps "$db" -c "SELECT count(*) FROM information_schema.columns WHERE table_schema='public' AND table_name='client_request_invitations' AND column_name IN ('invitation_draft_revision_id','approved_document_digest','document_approved_at')")" == 0 ]] || fail 'Review schema already changed.'
cat > "$work/fingerprint.sql" <<'SQL'
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SELECT format(
 'SELECT %L || ''|'' || count(*) || ''|'' || md5(COALESCE(string_agg(md5((to_jsonb(t) %s)::text), '''' ORDER BY md5((to_jsonb(t) %s)::text)), '''')) FROM %I.%I t;',
 schemaname || '.' || tablename,
 CASE WHEN tablename='client_request_invitations' THEN '-''invitation_draft_revision_id''-''approved_document_digest''-''document_approved_at''' ELSE '' END,
 CASE WHEN tablename='client_request_invitations' THEN '-''invitation_draft_revision_id''-''approved_document_digest''-''document_approved_at''' ELSE '' END,
 schemaname, tablename)
FROM pg_tables WHERE schemaname='public'
AND tablename NOT IN ('schema_migrations','ar_internal_metadata')
ORDER BY tablename \gexec
COMMIT;
SQL
fingerprint() { ps "$1" -q -f "$work/fingerprint.sql"; }
fingerprint "$db" > "$work/source.before"
[[ -s "$work/source.before" ]] || fail 'Missing source fingerprints.'
env -i HOME="$HOME" PATH=/usr/bin:/bin PGOPTIONS='-c default_transaction_read_only=on' \
  "$pg/pg_dump" -w -h "$socket" -p 5432 -U gor -Fc -f "$work/database.dump" "$db" >>"$log" 2>&1 || fail 'Review archive failed.'
(cd "$work" && sha256sum database.dump > SHA256SUMS && sha256sum --status -c SHA256SUMS)
"$pg/pg_restore" --exit-on-error --file=/dev/null "$work/database.dump" >>"$log" 2>&1 || fail 'Archive full read failed.'
fingerprint "$db" > "$work/source.after_dump"
cmp -s "$work/source.before" "$work/source.after_dump" || fail 'Review business data changed during archive; no scratch migration.'
# Unique scratch database on the pinned Unix socket. No existing database is
# overwritten, no public CONNECT, no drop, no reset, no application boot.
scratch="rc_ai44_rehearsal_$(date -u +%Y%m%d%H%M%S)_$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
[[ "$scratch" =~ ^rc_ai44_rehearsal_[0-9]{14}_[0-9a-f]{8}$ && "$scratch" != "$db" ]] || fail 'Scratch name guard.'
env -i HOME="$HOME" PATH=/usr/bin:/bin "$pg/createdb" -w -h "$socket" -p 5432 -U gor -T template0 "$scratch" >>"$log" 2>&1 || fail 'Scratch create failed.'
printf '%s\n' "$scratch" > "$work/scratch-db"
env -i HOME="$HOME" PATH=/usr/bin:/bin "$pg/psql" -X -w -v ON_ERROR_STOP=1 -h "$socket" -p 5432 -U gor -d "$scratch" -c "REVOKE CONNECT ON DATABASE \"$scratch\" FROM PUBLIC" >>"$log" 2>&1 || fail 'Scratch ACL failed.'
identity "$scratch"
env -i HOME="$HOME" PATH=/usr/bin:/bin "$pg/pg_restore" -w --exit-on-error --no-owner --no-privileges \
  -h "$socket" -p 5432 -U gor -d "$scratch" "$work/database.dump" >>"$log" 2>&1 || fail 'Scratch restore failed.'
fingerprint "$scratch" > "$work/scratch.before"
cmp -s "$work/source.before" "$work/scratch.before" || fail 'Restored rows differ.'
ps "$scratch" -c 'SELECT version FROM schema_migrations ORDER BY version' > "$work/scratch.versions.before"
cmp -s "$work/versions.before" "$work/scratch.versions.before" || fail 'Restored schema differs.'
printf 'REVIEW_ARCHIVE_AND_SCRATCH_RESTORE=PASS\n'
cat > "$work/migrate.rb" <<'RUBY'
require "active_record"
require "pg"
abort "Wrong ActiveRecord" unless ActiveRecord.version.to_s == "8.1.4.1"
socket, database, directory = ARGV
abort "Wrong scratch name" unless database.match?(/\Arc_ai44_rehearsal_[0-9]{14}_[0-9a-f]{8}\z/)
abort "Wrong socket" unless socket == "/var/run/postgresql" && File.socket?(File.join(socket, ".s.PGSQL.5432"))
ActiveRecord::Base.establish_connection(adapter: "postgresql", host: socket, port: 5432, database: database, username: "gor")
pool = ActiveRecord::Base.connection_pool
pool.with_connection do |c|
  abort "Wrong scratch" unless c.select_value("SELECT current_database()") == database &&
    c.select_value("SELECT inet_server_addr() IS NULL") == true &&
    c.select_value("SHOW server_version_num").to_i / 10_000 == 16
  versions = c.select_values("SELECT version FROM schema_migrations ORDER BY version")
  target = "20261205130000"
  abort "Already migrated" if versions.include?(target)
  ctx = ActiveRecord::MigrationContext.new([directory], pool.schema_migration, pool.internal_metadata)
  abort "Unexpected migration" unless ctx.migrations.map(&:version) == [target.to_i]
  ctx.migrate(target.to_i)
  abort "Unexpected migration ledger" unless c.select_values("SELECT version FROM schema_migrations ORDER BY version") == (versions + [target]).sort
end
puts "AI44_EXACT_MIGRATION=PASS"
RUBY
env -i HOME="$HOME" PATH="$ruby:/usr/bin:/bin" BUNDLE_GEMFILE="$review/Gemfile" BUNDLE_FROZEN=true RAILS_ENV=test \
  "$ruby/bundle" exec "$ruby/ruby" "$work/migrate.rb" "$socket" "$scratch" "$work/migrations" >>"$log" 2>&1 || fail 'Exact scratch migration failed. Private log retained.'
grep -qx AI44_EXACT_MIGRATION=PASS "$log" || fail 'Migration marker missing.'
fingerprint "$scratch" > "$work/scratch.after"
cmp -s "$work/scratch.before" "$work/scratch.after" || fail 'Existing business rows differ after migration.'
[[ "$(ps "$scratch" -c "SELECT count(*) FROM client_request_invitations WHERE invitation_draft_revision_id IS NOT NULL OR approved_document_digest IS NOT NULL OR document_approved_at IS NOT NULL")" == 0 ]] || fail 'Unexpected legacy binding.'
[[ "$(ps "$scratch" -c "SELECT count(*) FROM pg_constraint WHERE conrelid='public.client_request_invitations'::regclass AND conname='chk_client_invite_document_binding' AND convalidated")" == 1 ]] || fail 'Missing validated binding constraint.'
[[ "$(ps "$scratch" -c "SELECT count(*) FROM pg_constraint WHERE conrelid='public.client_request_invitations'::regclass AND confrelid='public.invitation_draft_revisions'::regclass AND contype='f' AND convalidated")" == 1 ]] || fail 'Missing revision FK.'
[[ "$(ps "$scratch" -c "SELECT count(*) FROM pg_index i JOIN pg_class n ON n.oid=i.indexrelid WHERE n.relname='idx_client_invite_revision_recipient' AND i.indisunique AND i.indisvalid AND i.indpred IS NOT NULL")" == 1 ]] || fail 'Missing partial unique index.'
fingerprint "$db" > "$work/source.final"
cmp -s "$work/source.before" "$work/source.final" || fail 'Review rows changed during rehearsal.'
ps "$db" -c 'SELECT version FROM schema_migrations ORDER BY version' > "$work/versions.final"
cmp -s "$work/versions.before" "$work/versions.final" || fail 'Review migration ledger changed.'
(cd "$work" && sha256sum --status -c SHA256SUMS)
[[ "$(git rev-parse HEAD)" == "$base" && -z "$(git status --porcelain)" ]] || fail 'Review worktree changed.'
printf 'AI44_EXACT_MIGRATION=PASS\nAI44_EXISTING_BUSINESS_ROWS_PRESERVED=PASS\nAI44_BINDING_CONSTRAINTS=PASS\nAI44_REVIEW_DB_AND_CHECKOUT_UNCHANGED=PASS\nAI44_SCRATCH_REHEARSAL=PASS\n'
printf 'No review migration, server restart, application boot, provider request or production connection.\n'
