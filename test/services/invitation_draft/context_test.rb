require "test_helper"
require "digest"
require_relative "../../support/owner_service_catalogue_test_data"

class InvitationDraftContextTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData

  setup do
    @owner = make_test_owner("context-owner@example.test")
    @workspace, @profile, @snapshot, = approved_profile_for(@owner)
  end

  test "context requires authorization and excludes foreign records and private prose" do
    other = make_test_owner("context-foreign@example.test")
    foreign, = approved_profile_for(other, capabilities: ["vue"])
    assert_no_difference "AiSpendEntry.count" do
      assert_raises(InvitationDraft::Context::Unavailable) do
        InvitationDraft::Context.new(owner: @owner, workspace: foreign, allow_private_classifications: true)
      end
      assert_raises(InvitationDraft::Context::Unavailable) do
        InvitationDraft::Context.new(owner: @owner, workspace: @workspace)
      end
      context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace,
        allow_private_classifications: true,
        history: [{ "approved" => true, "summary" => "Owner supplied summary of Rails form repair" }])
      data = context.payload
      assert_equal %w[rails react], data.fetch("capabilities").map { |row| row.fetch("domain") }
      assert_equal %w[regulated security], data.fetch("hard_exclusions")
      assert_equal "ai_assisted", data.fetch("capabilities").last.fetch("delivery_mode")
      assert_equal 3, context.evidence_ids.size
      assert_equal "self_reported", data.fetch("prior_work").first.fetch("evidence_status")
      refute_includes JSON.generate(data), "Fictional test-only owner profile"
      refute_includes JSON.generate(data), "Fictional conditional work"
      refute_includes JSON.generate(data), "Synthetic policy"
      refute_includes JSON.generate(data), '"domain":"vue"'
      data["capabilities"].clear
      assert_equal 2, context.payload.fetch("capabilities").size
    end
  end

  test "unapproved history and stale profile fail closed" do
    assert_raises(InvitationDraft::Context::Unavailable) do
      InvitationDraft::Context.new(owner: @owner, workspace: @workspace,
        allow_private_classifications: true,
        history: [{ "approved" => false, "summary" => "Not authorized" }])
    end
    @profile.update!(onboarding_state: "draft")
    assert_raises(InvitationDraft::Context::Unavailable) do
      InvitationDraft::Context.new(owner: @owner, workspace: @workspace.reload,
        allow_private_classifications: true)
    end
  end
end
