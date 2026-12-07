require "test_helper"
require_relative "../support/owner_service_catalogue_test_data"

class OwnerDiscoveryLibraryTest < ActionDispatch::IntegrationTest
  include OwnerServiceCatalogueTestData

  setup do
    @owner = make_test_owner("profile-library-owner@example.test")
    @other = make_test_owner("profile-library-other@example.test")
    @profile = @owner.create_owner_workspace!.create_professional_profile!
    @other.create_owner_workspace!.create_professional_profile!
    @service = OwnerIntelligence::ProfessionalDiscovery.new(owner: @owner, profile: @profile)
    @source = @service.read.fetch("source_digest")
    @service.append_round!(source_digest: @source, base_revision: 0, locale: "en", proposal: {
      "questions" => [{ "text" => "Private library fictional question", "options" => ["Tailoring", "Photography"], "multiple" => false, "source_ids" => [] }]
    })
    @revision = @service.save_answer!(source_digest: @source, base_revision: 1, question_id: "Q-1",
      selected: ["O-1"], note: "Private library fictional answer")
  end

  def login(user)
    post account_session_path, params: { email: user.email, password: OwnerServiceCatalogueTestData::PASSWORD }
    assert_response :redirect
  end

  test "library lists own revision metadata and exact link without payload or export" do
    login(@owner)
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "ActivityEvent.count"] do
      get owner_artifacts_path(kind: "profile_discovery")
      assert_response :success
      assert_equal "private, no-store", response.headers["Cache-Control"]
      assert_select "[data-kind='profile_discovery'][data-discovery-revision-id=?]", @revision.id.to_s do
        assert_select "a[href=?]", owner_practice_path(workflow: "profile_discovery", revision_id: @revision.id)
      end
      refute_includes response.body, "Private library fictional answer"
      refute_includes response.body, "Private library fictional question"
      refute_includes response.body, @source
      get export_owner_artifact_path(kind: "profile_discovery", id: @revision.id)
      assert_response :not_found
      get owner_practice_path(workflow: "profile_discovery", revision_id: @revision.id)
      assert_response :success
      assert_select "#wa-discovery-historical-revision p", text: "Private library fictional answer"
    end
  end

  test "foreign owner cannot list or export another profile revision" do
    login(@other)
    get owner_artifacts_path(kind: "profile_discovery")
    assert_response :success
    assert_select "[data-discovery-revision-id]", count: 0
    get export_owner_artifact_path(kind: "profile_discovery", id: @revision.id)
    assert_response :not_found
    get owner_practice_path(workflow: "profile_discovery", revision_id: @revision.id)
    assert_response :not_found
  end
end
