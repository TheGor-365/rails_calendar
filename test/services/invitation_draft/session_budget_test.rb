require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class InvitationDraftSessionBudgetTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData

  setup do
    @owner = make_test_owner("budget-owner@example.test")
    @workspace, @profile, = approved_profile_for(@owner)
    @draft = @workspace.invitation_draft_sessions.create!(creation_key: "a" * 32,
      title: "Repair Rails form", goal: "Restore correct form submission", locale: "ru")
  end

  test "single authorization covers different operations and exhausted budget cannot reserve" do
    budget = InvitationDraft::SessionBudget
    budget.authorize!(@draft, revision: @draft.lock_version, cents: 20, consent: true)
    assert budget.authorized?(@draft, nil)
    refute budget.authorized?(@draft, false)
    first, fresh = reserve("a", "invitation_discover_v1")
    assert fresh
    assert_equal @draft.id, first.invitation_draft_session_id
    AiSpendLedger.settle!(entry: first, response: { "usage" => { "cost_in_usd_ticks" => 1_000_000_000 } }, result: {})
    second, fresh = reserve("b", "invitation_compose_v1")
    assert fresh
    AiSpendLedger.uncertain!(entry: second)
    assert_equal 1_000_000_000, budget.summary(@draft).fetch(:billed_ticks)
    assert_equal 1_000_000_000, budget.summary(@draft).fetch(:held_ticks)
    assert_equal 0, budget.summary(@draft).fetch(:remaining_ticks)
    assert_no_difference "AiSpendEntry.count" do
      assert_raises(AiSpendLedger::LimitReached) { reserve("c", "invitation_refine_v1") }
      cached, fresh = reserve("a", "invitation_discover_v1")
      refute fresh
      assert_equal first.id, cached.id
      assert_raises(AiSpendLedger::ReplayBlocked) { reserve("b", "invitation_compose_v1") }
    end
    budget.authorize!(@draft, revision: @draft.reload.lock_version, cents: 30, consent: true)
    assert_equal 1_000_000_000, budget.summary(@draft).fetch(:remaining_ticks)
    budget.revoke!(@draft, revision: @draft.reload.lock_version)
    assert_no_difference "AiSpendEntry.count" do
      assert_raises(AiSpendLedger::Unavailable) { reserve("c", "invitation_refine_v1") }
    end
    assert_equal 1_000_000_000, budget.summary(@draft).fetch(:remaining_ticks)
  end

  test "development policy skips session ceiling without weakening authorization or replay" do
    budget = InvitationDraft::SessionBudget
    budget.authorize!(@draft, revision: @draft.lock_version, cents: 10, consent: true)
    DevelopmentAiPolicy.stub(:uncapped?, true) do
      first, = reserve("a", "invitation_discover_v1")
      AiSpendLedger.settle!(entry: first, response: { "usage" => { "cost_in_usd_ticks" => 1_000_000_000 } }, result: {})
      second, fresh = reserve("b", "invitation_compose_v1")
      assert fresh
      AiSpendLedger.uncertain!(entry: second)
      assert_raises(AiSpendLedger::ReplayBlocked) { reserve("b", "invitation_compose_v1") }
      budget.revoke!(@draft, revision: @draft.reload.lock_version)
      assert_raises(AiSpendLedger::Unavailable) { reserve("c", "invitation_refine_v1") }
    end
  end

  test "expiry and other session identity cannot reuse consent or charged result" do
    budget = InvitationDraft::SessionBudget
    budget.authorize!(@draft, revision: @draft.lock_version, cents: 20, consent: true)
    entry, = reserve("a", "invitation_discover_v1")
    AiSpendLedger.settle!(entry: entry, response: { "usage" => { "cost_in_usd_ticks" => 100_000 } }, result: {})
    other = @workspace.invitation_draft_sessions.create!(creation_key: "b" * 32,
      title: "Other Rails form", goal: "Restore another form submission", locale: "ru")
    refute budget.authorized?(other, nil)
    assert_no_difference "AiSpendEntry.count" do
      assert_raises(AiSpendLedger::ReplayBlocked) do
        budget.reserve!(draft: other, consent: true, professional_profile: @profile,
          operation: "invitation_discover_v1", model: "grok-test", request_digest: "a" * 64)
      end
      travel 25.hours do
        refute budget.authorized?(@draft.reload, nil)
        assert_raises(AiSpendLedger::Unavailable) { reserve("b", "invitation_compose_v1") }
      end
    end
  end

  private

  def reserve(char, operation)
    InvitationDraft::SessionBudget.reserve!(draft: @draft, consent: nil,
      professional_profile: @profile, operation: operation, model: "grok-test", request_digest: char * 64)
  end
end
