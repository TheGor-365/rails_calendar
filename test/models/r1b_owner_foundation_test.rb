require "test_helper"

class R1bOwnerFoundationTest < ActiveSupport::TestCase
  setup do
    @owner = User.create!(email: "r1b-owner-a@example.test", role: "owner", password: "synthetic-r1b-password")
    @other = User.create!(email: "r1b-owner-b@example.test", role: "owner", password: "synthetic-r1b-password")
    @profile = @owner.create_owner_workspace!.create_professional_profile!
    @foreign = @other.create_owner_workspace!.create_professional_profile!
  end

  test "owner workspace and immutable approved context stay scoped" do
    client = User.create!(email: "r1b-client@example.test", role: "client", password: "synthetic-r1b-password",
      email_verified_at: Time.current, signup_consent_at: Time.current, signup_policy_version: "synthetic")
    assert_not Workspace.new(owner_user: client).valid?
    assert_not Workspace.new(owner_user: @owner).valid?
    assert_equal @profile.id, @owner.reload.owner_workspace.professional_profile.id
    assert_not_equal @profile.id, @other.reload.owner_workspace.professional_profile.id
    %w[A B C D E F].each do |key|
      @profile.owner_interview_answers.create!(section_key: key, selected_options: [], unsure: true)
    end
    payload = OwnerIntelligence::Compiler.build(profile: @profile, headline: "Synthetic profile",
      private_summary: "Synthetic private text", public_summary: "Synthetic public draft")
    snapshot = @profile.professional_context_snapshots.create!(version: 1, payload: payload,
      digest: Digest::SHA256.hexdigest(JSON.generate(payload)), approved_at: Time.current)
    assert_equal snapshot, @profile.approved_snapshot
    assert_nil @foreign.approved_snapshot
    assert_raises(ActiveRecord::ReadOnlyError) { snapshot.update!(version: 2) }
    assert_raises(ActiveRecord::ReadOnlyError) { snapshot.destroy! }
  end

  test "profile ledger replay is scoped and global reservations remain accounted" do
    first, fresh = AiSpendLedger.reserve!(professional_profile: @profile, operation: "synthetic_profile",
      model: "synthetic_model", request_digest: "a" * 64)
    assert fresh
    AiSpendLedger.settle!(entry: first, response: { "usage" => { "cost_in_usd_ticks" => 1200 } },
      result: { "synthetic" => true })
    same, fresh = AiSpendLedger.reserve!(professional_profile: @profile, operation: "synthetic_profile",
      model: "synthetic_model", request_digest: "a" * 64)
    assert_equal first.id, same.id
    assert_not fresh
    assert_raises(AiSpendLedger::ReplayBlocked) do
      AiSpendLedger.reserve!(professional_profile: @foreign, operation: "synthetic_profile",
        model: "synthetic_model", request_digest: "a" * 64)
    end
    assert_raises(AiSpendLedger::ReplayBlocked) do
      AiSpendLedger.reserve!(professional_profile: @profile, operation: "other_operation",
        model: "synthetic_model", request_digest: "a" * 64)
    end
    second, = AiSpendLedger.reserve!(professional_profile: @foreign, operation: "synthetic_profile",
      model: "synthetic_model", request_digest: "b" * 64)
    AiSpendLedger.uncertain!(entry: second)
    assert_equal 1200, AiSpendLedger.profile_spend_summary(professional_profile: @profile)[:billed_ticks]
    assert_equal 0, AiSpendLedger.profile_spend_summary(professional_profile: @profile)[:held_ticks]
    assert_equal 0, AiSpendLedger.profile_spend_summary(professional_profile: @foreign)[:billed_ticks]
    assert_equal AiSpendLedger::PER_CALL_RESERVE_TICKS, AiSpendLedger.spend_summary[:held_ticks]
    assert_raises(AiSpendLedger::Unavailable) do
      AiSpendLedger.reserve!(operation: "synthetic_profile", model: "synthetic_model", request_digest: "c" * 64)
    end
  end
end
