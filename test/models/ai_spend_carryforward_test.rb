require "test_helper"
require "digest"
require_relative "../support/owner_service_catalogue_test_data"

class AiSpendCarryforwardTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData

  setup do
    travel_to Time.utc(2025, 6, 15, 12)
    @owner = make_test_owner("history-owner@example.test")
    @profile = @owner.create_owner_workspace!.create_professional_profile!
    @other = make_test_owner("history-other@example.test")
    @other_profile = @other.create_owner_workspace!.create_professional_profile!
  end

  teardown do
    travel_back
  end

  def historical(n, amount:, at: 2.months.ago, owner: @owner)
    {
      request_digest: Digest::SHA256.hexdigest("fictional-history-#{n}"),
      subject_kind: owner ? "profile" : "retired_intake",
      owner_user_id: owner&.id, charged_ticks: amount, occurred_at: at
    }
  end

  def import(*rows)
    AiSpendLedger.import_settled_history!(rows: rows)
  end

  def reserve(profile, n, digest: nil)
    AiSpendLedger.reserve!(professional_profile: profile, operation: "fictional_history",
      model: "test-model", request_digest: digest || Digest::SHA256.hexdigest("fictional-new-#{n}"))
  end

  test "historical metadata import is idempotent, immutable and does not create attempts" do
    row = historical(1, amount: 12345)
    assert_no_difference ["AiSpendEntry.count", "ActivityEvent.count", "DomainOutboxEvent.count", "IntakeAiQuota.count"] do
      assert_equal 1, import(row)
      assert_equal 0, import(row)
    end
    retained = AiSpendCarryforward.find_by!(request_digest: row[:request_digest])
    assert retained.readonly?
    assert_raises(ActiveRecord::ReadOnlyRecord) { retained.update!(charged_ticks: 0) }
    assert_equal 12345, AiSpendLedger.spend_summary.fetch(:billed_ticks)
    assert_equal 0, AiSpendLedger.spend_summary.fetch(:held_ticks)
    assert_raises(AiSpendLedger::ReplayBlocked) { reserve(@profile, 1, digest: row[:request_digest]) }
    assert_raises(AiSpendLedger::ReplayBlocked) { import(row.merge(charged_ticks: 12346)) }
  end

  test "profile historical charges follow the retained owner but not another owner" do
    import(historical(2, amount: 4_500_000_000))
    assert_raises(AiSpendLedger::LimitReached) { reserve(@profile, 2) }
    assert reserve(@other_profile, 3).last
  end

  test "retired intake charges contribute globally but not to a new profile allocation" do
    import(historical(3, amount: 4_900_000_000, owner: nil))
    assert reserve(@profile, 4).last
    assert_equal 4_900_000_000, AiSpendLedger.spend_summary.fetch(:billed_ticks)
    import(historical(4, amount: 15_000_000_000, owner: nil))
    assert_raises(AiSpendLedger::LimitReached) { reserve(@other_profile, 5) }
  end

  test "historical UTC periods use original occurrence rather than import time" do
    import(historical(5, amount: 4_900_000_000, at: 1.month.ago, owner: nil))
    assert reserve(@profile, 6).last
    import(historical(6, amount: 3_100_000_000, at: Time.current, owner: nil))
    assert_raises(AiSpendLedger::LimitReached) { reserve(@other_profile, 7) }
  end

  test "active overlap or invalid later row rolls the full import back" do
    entry, = reserve(@profile, 8)
    overlap = historical(7, amount: 9).merge(request_digest: entry.request_digest)
    assert_no_difference "AiSpendCarryforward.count" do
      assert_raises(AiSpendLedger::ReplayBlocked) do
        import(historical(8, amount: 10), overlap)
      end
      assert_raises(AiSpendLedger::Unavailable) do
        import(historical(9, amount: 11), historical(10, amount: 12).merge(result: {}))
      end
    end
    assert_equal "reserved", entry.reload.status
  end

  test "invalid profile owner or noninteger amount cannot be imported" do
    assert_no_difference "AiSpendCarryforward.count" do
      assert_raises(ActiveRecord::RecordInvalid) do
        import(historical(11, amount: 1).merge(owner_user_id: make_test_client("history-client@example.test").id))
      end
      assert_raises(AiSpendLedger::Unavailable) do
        import(historical(12, amount: 1.5))
      end
    end
  end
end
