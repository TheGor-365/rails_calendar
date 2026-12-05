# Run only in the fresh, disposable PostgreSQL 18 CI service, outside
# transactional test fixtures. All provider requests are intercepted.
require "timeout"
require "digest"
require "net/http"
require "json"

def check(condition, message)
  raise message unless condition
end

check(ENV["GITHUB_ACTIONS"] == "true" && Rails.env.test?, "CI-only test")
check(ENV["RC_LOCAL_TEST_DATABASE_URL"] == "postgresql://postgres:postgres@127.0.0.1:5432/ruby_calendar_pg18_compat", "Unexpected test DB URL")
check(ENV["DATABASE_URL"].blank? && ENV["RC_LOCAL_DEV_DATABASE_URL"].blank? &&
  ENV["XAI_API_KEY"].blank?, "Unexpected external environment")
db = ActiveRecord::Base.connection
check(db.select_value("SELECT current_database()") == "ruby_calendar_pg18_compat" &&
  db.select_value("SHOW server_version_num").to_i / 10_000 == 18 &&
  !db.transaction_open? && User.count.zero? && AiSpendEntry.count.zero?, "Fresh PG18 required")

ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
ENV["RC_GROK_ENABLED"] = "true"
ENV["XAI_API_KEY"] = "xai-synthetic-only-no-real-network"
def build_actor(suffix)
  owner = User.create!(email: "task-race-#{suffix}@example.test", role: "owner",
    password: "synthetic-task-race-password")
  workspace = owner.create_owner_workspace!
  profile = workspace.create_professional_profile!(onboarding_state: "approved")
  profile.professional_context_snapshots.create!(version: 1,
    digest: Digest::SHA256.hexdigest("synthetic-#{suffix}"),
    approved_at: Time.current, payload: { "headline" => "Synthetic owner #{suffix}",
      "public_summary_draft" => "Fictional Rails scope" })
  [owner, workspace]
end

def build_task(workspace, suffix)
  draft = workspace.invitation_draft_sessions.create!(title: "Synthetic task #{suffix}",
    goal: "Private synthetic owner goal #{suffix}", locale: "en",
    creation_key: SecureRandom.hex(16))
  InvitationDraft::SessionBudget.authorize!(draft, revision: draft.lock_version,
    cents: 20, consent: true)
  draft
end

def prepare(owner, draft, brief)
  OwnerAi::TaskContextReview.prepare(owner: owner, draft_id: draft.id,
    operation: "plan_outline", brief: brief).fetch("review_token")
end

def generate(owner_id, workspace_id, draft_id, brief, token)
  OwnerAi::Composer.new(workspace: Workspace.find(workspace_id)).generate_for_task!(
    owner: User.find(owner_id), draft: InvitationDraftSession.find(draft_id), brief: brief,
    review_token: token, share_approved: true, paid_consent: true)
end

def worker(mode, &block)
  Thread.new do
    Thread.current[:task_race_mode] = mode
    ActiveRecord::Base.connection_pool.with_connection { block.call }
  end
end

def await(queue)
  Timeout.timeout(15) { queue.pop }
end

def finish(thread)
  check(thread.join(20), "Worker did not finish")
  thread.value
end

def expect_error(type)
  yield
  raise "Expected #{type}"
rescue type
  true
end

owner_a, workspace_a = build_actor("a")
owner_b, workspace_b = build_actor("b")
task_a = build_task(workspace_a, "a")
task_b = build_task(workspace_b, "b")
task_c = build_task(workspace_a, "c")
task_d = build_task(workspace_b, "d")
brief = "Suggest a synthetic plan based on the reviewed saved metadata."
token_a = prepare(owner_a, task_a, brief)
token_b = prepare(owner_b, task_b, brief)
token_c = prepare(owner_a, task_c, brief)
token_d = prepare(owner_b, task_d, brief)
network_entered, network_release = Queue.new, Queue.new
quota_entered, quota_release = Queue.new, Queue.new
requests = Queue.new
# Intercept before any real connection can be opened, even for unexpected calls.
http = Object.new
http.define_singleton_method(:request) do |request|
  payload = JSON.parse(request.body)
  mode = Thread.current[:task_race_mode]
  requests << [mode, payload]
  if mode == :pause_network
    network_entered << true
    await(network_release)
  elsif mode == :broken_network
    raise IOError, "Synthetic connection closed"
  end
  Struct.new(:code, :body).new("200", JSON.generate(
    status: "completed", id: "synthetic-#{mode}",
    output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(
      heading: "Synthetic task plan", draft: "Clarify the fictional task and review its unknown requirements.",
      questions: [], cautions: [], next_step: "Review proposal.") }] }],
    usage: { input_tokens: 100, output_tokens: 100, total_tokens: 200, cost_in_usd_ticks: 120_000 }))
end
Net::HTTP.define_singleton_method(:start) do |*_args, **_kwargs, &block|
  raise "Unexpected HTTP use" unless block
  block.call(http)
end
original_quota = IntakeAiQuota.method(:reserve_call!)
IntakeAiQuota.define_singleton_method(:reserve_call!) do
  if Thread.current[:task_race_mode] == :pause_quota
    quota_entered << true
    await(quota_release)
  end
  original_quota.call
end

# A real committed reservation is visible to another connection before the
# first provider response. Same task is rejected; another owner proceeds.
first = worker(:pause_network) { generate(owner_a.id, workspace_a.id, task_a.id, brief, token_a) }
await(network_entered)
check(task_a.ai_spend_entries.where(status: "reserved").count == 1, "Reservation not committed")
duplicate = worker(:duplicate) do
  expect_error(OwnerAi::Composer::Unavailable) { generate(owner_a.id, workspace_a.id, task_a.id, brief, token_a) }
end
finish(duplicate)
other = worker(:other_owner) { generate(owner_b.id, workspace_b.id, task_b.id, brief, token_b) }
entry_b = finish(other)
check(entry_b.status == "settled" && entry_b.invitation_draft_session_id == task_b.id, "Independent owner blocked or misbound")
check(requests.size == 2, "Duplicate provider request")
# Owner edit while the first request is in flight must not block on network
# I/O. Result is historical, never an automatic write to the edited task.
worker_edit = worker(:edit) { InvitationDraftSession.find(task_a.id).update!(goal: "Changed synthetic goal after dispatch") }
finish(worker_edit)
network_release << true
entry_a = finish(first)
check(entry_a.status == "settled" && entry_a.invitation_draft_session_id == task_a.id, "First result lost")
check(entry_a.result["task_context_revision"] != OwnerAi::TaskContext.read(owner: owner_a, draft_id: task_a.id).fetch("context_revision"), "Stale result accepted as current")
check(task_a.reload.goal == "Changed synthetic goal after dispatch" && task_a.ai_spend_entries.count == 1, "Duplicate or overwritten task")
# Same settled request remains free.
replay = worker(:replay) { generate(owner_b.id, workspace_b.id, task_b.id, brief, token_b) }
check(finish(replay).id == entry_b.id && requests.size == 2, "Replay charged twice")
puts "TASK_PLAN_CONCURRENT_DUPLICATE_AND_INDEPENDENT_OWNER=PASS"
puts "TASK_PLAN_IN_FLIGHT_EDIT_AND_SETTLED_REPLAY=PASS"

# Change committed after reservation, before the final provider validation.
# This must cancel the reserved charge without transmitting anything.
third = worker(:pause_quota) do
  expect_error(InvitationDraftSession::Conflict) { generate(owner_a.id, workspace_a.id, task_c.id, brief, token_c) }
end
await(quota_entered)
check(task_c.ai_spend_entries.where(status: "reserved").count == 1, "Preflight reservation missing")
finish(worker(:revoke) do
  fresh = InvitationDraftSession.find(task_c.id)
  InvitationDraft::SessionBudget.revoke!(fresh, revision: fresh.lock_version)
end)
quota_release << true
finish(third)
cancelled = task_c.ai_spend_entries.sole
check(cancelled.status == "cancelled" && cancelled.reserved_ticks.zero? && requests.size == 2, "Revoked request transmitted or charged")
puts "TASK_PLAN_REVOKE_BEFORE_DISPATCH=PASS"

# Ambiguous network failure holds the budget and blocks another paid attempt.
failure = worker(:broken_network) do
  expect_error(OwnerAi::Composer::Unavailable) { generate(owner_b.id, workspace_b.id, task_d.id, brief, token_d) }
end
finish(failure)
uncertain = task_d.ai_spend_entries.sole
check(uncertain.status == "uncertain" && uncertain.reserved_ticks == AiSpendLedger::PER_CALL_RESERVE_TICKS, "Ambiguous charge not held")
finish(worker(:retry_blocked) do
  expect_error(OwnerAi::Composer::Unavailable) { generate(owner_b.id, workspace_b.id, task_d.id, brief, token_d) }
end)
check(requests.size == 3 && AiSpendEntry.count == 4, "Unexpected provider or ledger attempts")
check(AiSpendLedger.spend_summary[:held_ticks] == AiSpendLedger::PER_CALL_RESERVE_TICKS &&
  AiSpendLedger.spend_summary[:billed_ticks] == 240_000, "Wrong held/billed totals")
until requests.empty?
  _, payload = requests.pop
  source = JSON.parse(payload.fetch("input").last.fetch("content"))
  check(source.fetch("reviewed_task_metadata").keys.sort == %w[latest_document_number more_receipts receipts task_revision task_state version], "Unexpected context fields")
  check(!source.to_json.include?("Private synthetic owner goal"), "Private goal leaked")
end
puts "TASK_PLAN_AMBIGUOUS_NETWORK_RETRY_BLOCKED=PASS"
puts "TASK_PLAN_PG18_CONCURRENCY=PASS"
puts "REAL_PAID_AI_CALLS=ZERO"
