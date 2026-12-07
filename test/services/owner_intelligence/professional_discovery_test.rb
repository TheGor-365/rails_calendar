require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class ProfessionalDiscoveryTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData
  Service = OwnerIntelligence::ProfessionalDiscovery

  setup do
    @owner = make_test_owner("professional-discovery-owner@example.test")
    @workspace = @owner.create_owner_workspace!
    @profile = @workspace.create_professional_profile!
    @service = Service.new(owner: @owner, profile: @profile)
  end

  def proposal
    { "questions" => [{ "text" => "Which professional fields do you work in?",
      "options" => ["Photography", "Tailoring"], "source_ids" => [], "multiple" => true }] }
  end

  test "empty read is side effect free and owner revision resumes after reload" do
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "OwnerInterviewAnswer.count",
      "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
      assert_equal "empty", @service.read.fetch("state")
      assert_empty @service.read.fetch("sources")
    end
    source = @service.read.fetch("source_digest")
    first = @service.append_round!(source_digest: source, base_revision: 0, locale: "en", proposal: proposal)
    assert_equal 1, first.version
    args = { source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "Portraits" }
    assert_no_difference ["AiSpendEntry.count", "OwnerInterviewAnswer.count", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
      assert_difference "ProfessionalDiscoveryRevision.count", 1 do
        second = @service.save_answer!(**args)
        assert_equal 2, second.version
        assert_equal second.id, @service.save_answer!(**args).id
      end
    end
    resumed = Service.new(owner: @owner.reload, profile: @profile.reload).read
    assert_equal 2, resumed.fetch("revision")
    assert_equal "Portraits", resumed.dig("plan", "answers", "Q-1", "note")
    assert_equal 1, resumed.dig("progress", "answered")
    assert_equal "draft", @profile.reload.onboarding_state
    assert_empty first.reload.payload.fetch("answers")
    assert first.readonly?
    assert_raises(ActiveRecord::ReadOnlyRecord) { first.update_column(:version, 8) }
    assert_raises(ActiveRecord::ReadOnlyError) { first.destroy }
    assert_raises(Service::Conflict) { @service.save_answer!(**args.merge(selected: ["O-2"])) }
  end

  test "owner scope and fresh source enforced; no stale plan attachment" do
    foreign = make_test_owner("professional-discovery-foreign@example.test")
    client = make_test_client("professional-discovery-client@example.test")
    [foreign, client, nil].each do |actor|
      assert_raises(ActiveRecord::RecordNotFound) { Service.new(owner: actor, profile: @profile) }
    end
    source = @service.read.fetch("source_digest")
    @service.append_round!(source_digest: source, base_revision: 0, locale: "ru", proposal: proposal)
    @profile.owner_interview_answers.create!(section_key: "A", selected_options: ["other"], notes: "Old manual source")
    assert_equal "stale", @service.read.fetch("state")
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count"] do
      assert_raises(Service::Conflict) do
        @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
      end
      assert_raises(Service::Conflict) do
        @service.append_round!(source_digest: @service.read.fetch("source_digest"), base_revision: 1, locale: "ru", proposal: proposal)
      end
    end
  end

  test "approved facts are scoped self-reports without private summary" do
    _, _, snapshot, = approved_profile_for(@owner)
    context = @service.read
    source = context.fetch("sources").sole
    assert_equal "owner_self_reported", source.fetch("status")
    assert_equal snapshot.version, source.fetch("revision")
    refute_includes context.to_json, snapshot.payload.fetch("private_summary")
    candidate = proposal
    candidate["questions"].first["source_ids"] = ["S-1"]
    row = @service.append_round!(source_digest: context.fetch("source_digest"),
      base_revision: 0, locale: "en", proposal: candidate)
    assert_equal 1, row.version
    assert_equal snapshot.id, row.payload.fetch("source_manifest").sole.fetch("record_id")
    assert_equal snapshot.digest, row.payload.fetch("source_manifest").sole.fetch("digest")
  end
end
