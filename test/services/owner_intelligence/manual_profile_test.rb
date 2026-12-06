require "test_helper"

class R1bManualProfileTest < ActiveSupport::TestCase
  setup do
    @owner = User.create!(email: "r1b-manual-owner@example.test", role: "owner", password: "synthetic-r1b-password")
    @other = User.create!(email: "r1b-manual-other@example.test", role: "owner", password: "synthetic-r1b-password")
    @service = OwnerIntelligence::ManualProfile.new(owner: @owner)
    @summary = { headline: "Rails application repair", private_summary: "Small booking repairs after scoped diagnosis",
      public_summary: "Rails bug fixes and tests" }
  end

  test "read does not create and explicit start is idempotent and owner scoped" do
    assert_no_difference ["Workspace.count", "ProfessionalProfile.count"] do
      assert_nil @service.profile
    end
    profile = nil
    assert_difference ["Workspace.count", "ProfessionalProfile.count"], 1 do
      profile = @service.start!
    end
    assert_no_difference ["Workspace.count", "ProfessionalProfile.count"] do
      assert_equal profile, @service.start!
    end
    other = OwnerIntelligence::ManualProfile.new(owner: @other)
    assert_nil other.profile
    refute_equal profile.id, other.start!.id
    client = User.create!(email: "r1b-manual-client@example.test", role: "client", password: "synthetic-r1b-password",
      email_verified_at: Time.current, signup_consent_at: Time.current, signup_policy_version: "synthetic")
    assert_raises(ActiveRecord::RecordNotFound) { OwnerIntelligence::ManualProfile.new(owner: client) }
    assert_raises(ActiveRecord::RecordNotFound) { OwnerIntelligence::ManualProfile.new(owner: nil) }
  end

  test "answers retain immutable revisions and reject stale or invalid input" do
    profile = @service.start!
    args = { section_key: "B", selected_options: %w[rails ruby], notes: "", unsure: false, base_revision: 0 }
    answer = @service.save_answer!(**args)
    assert_equal %w[ruby rails], answer.selected_options
    assert_equal 1, answer.revision
    assert_no_difference ["OwnerInterviewAnswer.count", "OwnerInterviewAnswerRevision.count", "AiSpendEntry.count"] do
      assert_equal answer.id, @service.save_answer!(**args).id
      assert_raises(OwnerIntelligence::ManualProfile::Stale) { @service.save_answer!(**args.merge(notes: "Stale")) }
      assert_raises(OwnerIntelligence::ManualProfile::Invalid) { @service.save_answer!(**args.merge(selected_options: ["other"], notes: " ")) }
      assert_raises(OwnerIntelligence::ManualProfile::Invalid) { @service.save_answer!(**args.merge(unsure: true)) }
    end
    changed = @service.save_answer!(**args.merge(base_revision: 1, selected_options: ["rails"]))
    assert_equal 2, changed.revision
    assert_equal %w[ruby rails], answer.owner_interview_answer_revisions.find_by!(revision: 1).snapshot.fetch("selected_options")
    assert_equal "draft", profile.reload.onboarding_state
    assert_nil profile.approved_snapshot
  end

  test "preview and explicit approval are scoped exact and atomic with no provider spend" do
    profile = @service.start!
    assert_raises(OwnerIntelligence::ManualProfile::Invalid) { @service.preview(**@summary) }
    fill_interview(@service)
    review = nil
    assert_no_difference ["ProfessionalContextSnapshot.count", "ProfessionalCapability.count", "WorkPolicy.count", "AiSpendEntry.count"] do
      review = @service.preview(**@summary)
      assert_raises(OwnerIntelligence::ManualProfile::Invalid) { @service.approve!(**@summary, review_token: review[:review_token], confirmed: false) }
      assert_raises(OwnerIntelligence::ManualProfile::Stale) { @service.approve!(**@summary.merge(headline: "Changed title"), review_token: review[:review_token], confirmed: true) }
    end
    other = OwnerIntelligence::ManualProfile.new(owner: @other)
    foreign = other.start!
    fill_interview(other)
    assert_raises(OwnerIntelligence::ManualProfile::Stale) { other.approve!(**@summary, review_token: review[:review_token], confirmed: true) }
    snapshot = nil
    assert_no_difference "AiSpendEntry.count" do
      assert_difference ["ProfessionalContextSnapshot.count", "WorkPolicy.count"], 1 do
        snapshot = @service.approve!(**@summary, review_token: review[:review_token], confirmed: true)
      end
      assert_no_difference ["ProfessionalContextSnapshot.count", "ProfessionalCapability.count", "WorkPolicy.count"] do
        assert_equal snapshot.id, @service.approve!(**@summary, review_token: review[:review_token], confirmed: true).id
      end
    end
    assert_equal "approved", profile.reload.onboarding_state
    assert_equal ["rails"], profile.professional_capabilities.pluck(:domain)
    assert_equal ["private"], profile.professional_capabilities.pluck(:privacy_scope)
    assert_equal ["self_reported"], profile.professional_capabilities.pluck(:evidence_status)
    assert_nil foreign.reload.approved_snapshot
    @service.save_answer!(section_key: "B", selected_options: ["ruby"], notes: "", unsure: false, base_revision: 1)
    assert_equal "draft", profile.reload.onboarding_state
    assert_equal snapshot.id, profile.approved_snapshot.id
    assert_raises(OwnerIntelligence::ManualProfile::Stale) { @service.approve!(**@summary, review_token: review[:review_token], confirmed: true) }
    revised = @service.preview(**@summary)
    second = @service.approve!(**@summary, review_token: revised[:review_token], confirmed: true)
    assert_equal 2, second.version
    assert_equal ["rails"], profile.professional_capabilities.where(snapshot_version: 1).pluck(:domain)
    assert_equal ["ruby"], profile.professional_capabilities.where(snapshot_version: 2).pluck(:domain)
  end

  private

  def fill_interview(service)
    OwnerIntelligence::Catalog::KEYS.each do |key|
      choices = key == "B" ? ["rails"] : []
      service.save_answer!(section_key: key, selected_options: choices, notes: "", unsure: choices.empty?, base_revision: 0)
    end
  end
end
