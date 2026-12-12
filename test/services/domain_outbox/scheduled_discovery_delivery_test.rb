require "test_helper"
require "pg"
require_relative "../../support/owner_service_catalogue_test_data"

class DomainOutboxScheduledDiscoveryDeliveryTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData

  setup do
    @flag = DomainOutbox::ScheduledDiscoveryDelivery::ENABLE_FLAG
    @original_flag = ENV[@flag]
    ENV[@flag] = "true"
    @owner = make_test_owner("scheduled-discovery-owner@example.test")
    @other = make_test_owner("scheduled-discovery-other@example.test")
    @client = make_test_client("scheduled-discovery-client@example.test")
    @workspace = @owner.create_owner_workspace!
    @profile = @workspace.create_professional_profile!
    @foreign_workspace = @other.create_owner_workspace!
    @foreign_profile = @foreign_workspace.create_professional_profile!
    @now = Time.current.change(usec: 0) + 1.second
  end

  teardown do
    ENV[@flag] = @original_flag
  end

  test "worker is explicitly enabled, owner scoped and local CLI rejects test environment" do
    row = revision(@profile, @owner, 1)
    envelope = envelope_for(row)
    ENV.delete(@flag)

    assert_raises(DomainOutbox::ScheduledDiscoveryDelivery::Disabled) { run_batch }
    ENV[@flag] = "true"
    assert_raises(ArgumentError) { run_batch(owner: @client) }
    assert_raises(ArgumentError) { run_batch(owner: nil) }
    assert_raises(DomainOutbox::ScheduledDiscoveryDelivery::Disabled) { worker.run_local! }
    assert_equal "pending", envelope.reload.state
    assert_equal 0, envelope.attempts
  end

  test "only selected owner's discovery is delivered and recovered once without new spend" do
    row = revision(@profile, @owner, 1)
    foreign = revision(@foreign_profile, @other, 1)
    other_family = missing_source(source_type: "ProjectIntake", kind: "intake_created")
    key = "ProfessionalDiscoveryRevision:#{row.id}:profile_discovery_saved"
    # Test-only loss simulation of the derived projection, not the source.
    @workspace.activity_events.where(event_key: key).delete_all
    before = Activity::SavedTaskRevision.for(workspace: @workspace)

    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count",
      "AiSpendCarryforward.count", "IntakeAiQuota.count", "OwnerOutboxReplayRun.count",
      "DomainOutboxEvent.count"] do
      assert_difference "ActivityEvent.count", 1 do
        assert_equal({ status: "completed", attempted: 1, delivered: 1, failed: 0 }, run_batch)
      end
      assert_no_difference "ActivityEvent.count" do
        assert_equal({ status: "completed", attempted: 0, delivered: 0, failed: 0 }, run_batch)
      end
    end

    event = @workspace.activity_events.find_by!(event_key: key)
    assert_equal({ "version" => 1 }, event.metadata)
    assert Activity::Inbox.visible_for(owner: @owner).exists?(id: event.id)
    refute Activity::Inbox.visible_for(owner: @other).exists?(id: event.id)
    assert_not_equal before, Activity::SavedTaskRevision.for(workspace: @workspace)
    assert_equal "delivered", envelope_for(row).state
    assert_equal 1, envelope_for(row).attempts
    assert_equal "pending", envelope_for(foreign).state
    assert_equal "pending", other_family.reload.state
  end

  test "already projected event is acknowledged without duplicate activity" do
    row = revision(@profile, @owner, 1)
    assert_no_difference ["ActivityEvent.count", "AiSpendEntry.count"] do
      assert_equal 1, run_batch.fetch(:delivered)
      assert_equal 0, run_batch.fetch(:attempted)
    end
    assert_equal "delivered", envelope_for(row).state
  end

  test "failed delivery waits for due time and never reopens exhausted rows" do
    row = missing_source(state: "failed", attempts: 4, next_attempt_at: @now + 2.seconds)
    exhausted = missing_source(state: "failed", attempts: 5)

    assert_equal 0, run_batch.fetch(:attempted)
    assert_equal({ status: "completed", attempted: 1, delivered: 0, failed: 1 },
      run_batch(now: @now + 2.seconds))
    assert_equal 5, row.reload.attempts
    assert_nil row.next_attempt_at
    assert_equal 0, run_batch(now: @now + 1.day).fetch(:attempted)
    assert_equal 5, exhausted.reload.attempts
  end

  test "bounded batch never attempts more than 25 rows" do
    26.times { missing_source }
    result = run_batch
    assert_equal({ status: "completed", attempted: 25, delivered: 0, failed: 25 }, result)
    assert_equal 1, DomainOutboxEvent.where(workspace: @workspace, state: "pending").count
  end

  test "unfinished supervised command is not taken over" do
    row = revision(@profile, @owner, 1)
    command = OwnerOutboxReplayRun.create!(workspace: @workspace, owner_user: @owner,
      request_digest: "a" * 64, requested_limit: 1, started_at: @now, state: "running")
    assert_equal({ status: "manual_replay_pending", attempted: 0, delivered: 0, failed: 0 }, run_batch)
    assert_equal "running", command.reload.state
    assert_equal "pending", envelope_for(row).state
  end

  test "another PostgreSQL session holding worker lock prevents a concurrent batch" do
    row = revision(@profile, @owner, 1)
    connection = ActiveRecord::Base.connection
    # The independent session points to this exact isolated parallel test DB.
    other = PG.connect(connection.raw_connection.conninfo_hash.compact)
    other.exec("SELECT pg_advisory_lock(#{worker::ADVISORY_KEY})")
    assert_equal({ status: "busy", attempted: 0, delivered: 0, failed: 0 }, run_batch)
    assert_equal "pending", envelope_for(row).state
    other.close
    other = nil

    assert_equal 1, run_batch.fetch(:delivered)
    # A successful batch must release its session lock for the next worker.
    other = PG.connect(connection.raw_connection.conninfo_hash.compact)
    assert_equal "t", other.exec("SELECT pg_try_advisory_lock(#{worker::ADVISORY_KEY})").getvalue(0, 0)
  ensure
    other&.close
  end

  private

  def worker
    DomainOutbox::ScheduledDiscoveryDelivery
  end

  def run_batch(owner: @owner, now: @now)
    worker.run!(owner: owner, now: now)
  end

  def revision(profile, author, version)
    row = profile.professional_discovery_revisions.build(author: author, version: version,
      source_digest: "a" * 64, payload: { "note" => "Private fictional discovery answer" })
    row.digest = row.expected_digest
    row.save!
    row.reload
  end

  def envelope_for(row)
    DomainOutboxEvent.find_by!(source_type: "ProfessionalDiscoveryRevision", source_id: row.id)
  end

  def missing_source(source_type: "ProfessionalDiscoveryRevision", kind: "profile_discovery_saved",
    state: "pending", attempts: 0, next_attempt_at: nil)
    @missing_id = (@missing_id || 98_100_000) + 1
    DomainOutboxEvent.create!(workspace: @workspace, source_type: source_type,
      source_id: @missing_id, source_version: 1, kind: kind, occurred_at: @now - 1.minute,
      state: state, attempts: attempts, next_attempt_at: next_attempt_at)
  end
end
