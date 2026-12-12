require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class DomainOutboxProfessionalDiscoveryBackfillDryRunTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData

  setup do
    @owner = make_test_owner("discovery-audit-owner@example.test")
    @other = make_test_owner("discovery-audit-other@example.test")
    @client = make_test_client("discovery-audit-client@example.test")
    @workspace = @owner.create_owner_workspace!
    @profile = @workspace.create_professional_profile!
    @foreign_workspace = @other.create_owner_workspace!
    @foreign_profile = @foreign_workspace.create_professional_profile!
    @rows = (1..4).map { |version| revision(@profile, @owner, version) }
    @foreign = revision(@foreign_profile, @other, 1)
    envelopes(@rows[1]).delete_all
    activities(@rows[2]).delete_all
    envelopes(@rows[3]).delete_all
    activities(@rows[3]).delete_all
  end

  test "four reconciliation states are aggregated without private content or writes" do
    assert_no_difference counters do
      result = preview
      assert_equal 4, result[:inspected]
      %i[already_indexed projection_only envelope_only missing_both].each do |category|
        assert_equal 1, result.fetch(category)
      end
      assert_equal 0, result[:inconsistent_records]
      assert_equal 0, result[:ineligible_sources]
      assert_equal false, result[:payload_integrity_checked]
      assert_nil result[:next_cursor]
      assert_not_includes result.to_json, "Private fictional answer"
      assert_not_includes result.to_json, @rows.first.digest
      refute result.key?(:source_id)
      assert_equal result, preview
      assert_equal 1, preview(owner: @other)[:already_indexed]
    end
  end

  test "wrong source version time title and extra metadata cannot count as indexed" do
    envelopes(@rows[0]).update_all(source_version: 99)
    activities(@rows[1]).update_all(title: "Wrong private title")
    envelopes(@rows[2]).update_all(occurred_at: @rows[2].created_at + Rational(1, 1_000_000))
    assert_no_difference counters do
      result = preview
      assert_equal 3, result[:inconsistent_records]
      assert_equal 0, result[:already_indexed]
      assert_equal 1, result[:missing_both]
      assert_not_includes result.to_json, "Wrong private title"
    end

    envelopes(@rows[0]).update_all(source_version: @rows[0].version)
    activities(@rows[0]).update_all(metadata: { "version" => 1, "status" => "unexpected" })
    assert_equal 3, preview[:inconsistent_records]
  end

  test "wrong author and foreign workspace artifacts do not prove reconciliation" do
    ProfessionalDiscoveryRevision.where(id: @rows[0].id).update_all(author_id: @other.id)
    DomainOutboxEvent.create!(workspace: @foreign_workspace, source_type: "ProfessionalDiscoveryRevision",
      source_id: @rows[3].id, source_version: @rows[3].version, kind: "profile_discovery_saved",
      occurred_at: @rows[3].created_at, state: "pending")
    assert_no_difference counters do
      result = preview
      assert_equal 1, result[:ineligible_sources]
      assert_equal 1, result[:missing_both]
      assert_equal 0, result[:already_indexed]
      assert_equal 1, preview(owner: @other)[:inspected]
    end
  end

  test "opaque cursor pins ceiling and cannot be transferred or tampered with" do
    first = preview(limit: 2)
    cursor = first.fetch(:next_cursor)
    assert_equal 2, first[:inspected]
    assert first[:has_more]
    assert_kind_of String, cursor
    revision(@profile, @owner, 5)
    assert_no_difference counters do
      second = preview(limit: 2, cursor: cursor)
      assert_equal 2, second[:inspected]
      assert_equal 1, second[:missing_both]
      assert_equal 1, second[:envelope_only]
      refute second[:has_more]
      assert_nil second[:next_cursor]
      assert_raises(ArgumentError) { preview(owner: @other, cursor: cursor) }
      assert_raises(ArgumentError) { preview(cursor: cursor.reverse) }
      assert_raises(ArgumentError) { preview(owner: @client) }
      [nil, 0, 26, "5", 1.5].each do |bad|
        assert_raises(ArgumentError) { preview(limit: bad) }
      end
    end
  end

  test "absolute cursor expiry and scan budget fail closed" do
    state = {
      "owner_user_id" => @owner.id, "workspace_id" => @workspace.id,
      "source_type" => "ProfessionalDiscoveryRevision", "ceiling_id" => @rows.last.id,
      "after_id" => @rows.first.id, "scanned" => 249,
      "expires_at" => (Time.current + 15.minutes).to_i
    }
    crypto = scanner.send(:encryptor)
    cursor = crypto.encrypt_and_sign(state, purpose: scanner::CURSOR_PURPOSE,
      expires_at: Time.at(state.fetch("expires_at")))
    result = preview(cursor: cursor)
    assert_equal 1, result[:inspected]
    assert result[:scan_budget_exhausted]
    assert result[:has_more]
    assert_nil result[:next_cursor]
    travel 16.minutes do
      assert_raises(ArgumentError) { preview(cursor: cursor) }
    end
  end

  private

  def scanner
    DomainOutbox::ProfessionalDiscoveryBackfillDryRun
  end

  def preview(owner: @owner, limit: 25, cursor: nil)
    scanner.preview(owner: owner, limit: limit, cursor: cursor)
  end

  def revision(profile, author, version)
    row = profile.professional_discovery_revisions.build(author: author, version: version,
      source_digest: "a" * 64, payload: { "note" => "Private fictional answer" })
    row.digest = row.expected_digest
    row.save!
    row.reload
  end

  def envelopes(row)
    DomainOutboxEvent.where(workspace_id: @workspace.id,
      source_type: "ProfessionalDiscoveryRevision", source_id: row.id)
  end

  def activities(row)
    ActivityEvent.where(workspace_id: @workspace.id,
      subject_type: "ProfessionalDiscoveryRevision", subject_id: row.id)
  end

  def counters
    ["ProfessionalDiscoveryRevision.count", "DomainOutboxEvent.count", "ActivityEvent.count",
      "AiSpendEntry.count", "OwnerOutboxReplayRun.count"]
  end
end
