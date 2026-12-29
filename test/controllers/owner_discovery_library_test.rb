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

  test "library projects only current case identities without copying narrative, evidence or source data" do
    row = @service.start_adaptive!(source_digest: @source, base_revision: @revision.version, locale: "en", confirmation: true)
    declaration = { "kind" => "case", "label" => "Fictional tailoring work", "source_ids" => ["Q-1"] }
    row = @service.register_adaptive_entities!(source_digest: @source, base_revision: row.version,
      declarations: [declaration], confirmation: true)
    linked_id = row.payload.fetch("entities").sole.fetch("id")
    manual_id = @service.declare_adaptive_case!(source_digest: @source, base_revision: row.version, confirmation: true,
      input: { "label" => "Fictional photography exercise", "contribution" => "Private narrative canary: arranged lighting" })
    url = "https://example.com/private-library-source-canary"
    row = @service.save_adaptive_case_source_link!(source_digest: @source, base_revision: @service.read.fetch("revision"),
      case_id: linked_id, url: url, confirmation: true)
    path = owner_artifacts_path(kind: "portfolio_case")
    detail = owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq", case_detail_id: linked_id)

    login(@owner)
    GuidedDiscovery::CaseArtifact.stub(:review_sources, ->(**) { flunk "Library identity read must not inspect evidence bytes" }) do
      Net::HTTP.stub(:start, ->(*) { flunk "Library read must not call a provider or fetch a URL" }) do
        assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "ActivityEvent.count",
          "DomainOutboxEvent.count", "ActiveStorage::Attachment.count"] do
          %w[ru hy es en].each do |lang|
            post language_path, params: { locale: lang, return_to: path }
            get path
            assert_response :success
            assert_equal "private, no-store", response.headers["Cache-Control"]
            assert_select "button[data-kind='portfolio_case']", text: /#{Regexp.escape(I18n.t("artifact_library.kinds.portfolio_case", locale: lang))}/
            assert_select "[data-kind='portfolio_case'][data-portfolio-case-id]", count: 2
            assert_select "[data-portfolio-case-id=?][data-case-revision-id=?]", linked_id, row.id.to_s do
              assert_select "a.wa-record-row[href=?]", detail, count: 1
              assert_select ".wa-record-row__state", text: I18n.t("artifact_library.case_private", locale: lang)
            end
            assert_select "[data-portfolio-case-id=?]", manual_id, count: 1
            assert_select "[data-discovery-revision-id=?] a[href=?]", row.id.to_s,
              owner_practice_path(workflow: "profile_discovery", revision_id: row.id)
            [url, @source, row.digest, "Private narrative canary", "Private library fictional answer"].each do |private_value|
              refute_includes response.body, private_value
            end
          end
          get export_owner_artifact_path(kind: "portfolio_case", id: row.id)
          assert_response :not_found
          get export_owner_artifact_path(kind: "portfolio_case", id: linked_id)
          assert_response :not_found
        end
      end
    end

    get detail
    assert_response :success
    assert_select "[data-pf-source-state='self_reported']"
    corrected = @service.save_adaptive_answer!(source_digest: @source, base_revision: row.version,
      question_id: "Q-1", selected: ["O-2"], note: "")
    get path
    assert_response :success
    assert_select "[data-kind='portfolio_case'][data-portfolio-case-id]", count: 1
    assert_select "[data-portfolio-case-id=?]", linked_id, count: 0
    assert_select "[data-portfolio-case-id=?][data-case-revision-id=?]", manual_id, corrected.id.to_s
    assert_select "[data-discovery-revision-id=?]", row.id.to_s
    refute_includes response.body, "Fictional tailoring work"
    get detail
    assert_response :not_found

    rebound = @service.register_adaptive_entities!(source_digest: @source, base_revision: corrected.version,
      declarations: [declaration], confirmation: true)
    get path
    assert_response :success
    assert_select "[data-portfolio-case-id=?][data-case-revision-id=?]", linked_id, rebound.id.to_s, count: 1
    refute_includes response.body, url

    delete sign_out_path
    login(@other)
    get path
    assert_response :success
    assert_select "[data-portfolio-case-id]", count: 0
    refute_includes response.body, declaration.fetch("label")
    get detail
    assert_response :not_found
    delete sign_out_path
    login(make_test_client("case-library-client@example.test"))
    get path
    assert_response :not_found
    refute_includes response.body, declaration.fetch("label")
    delete sign_out_path
    get path
    assert_response :not_found
  end

  test "legacy and empty profiles offer an empty portfolio category without synthetic cases" do
    login(@owner)
    get owner_artifacts_path(kind: "portfolio_case")
    assert_response :success
    assert_select "button[data-kind='portfolio_case'] strong", text: "0"
    assert_select "[data-portfolio-case-id]", count: 0
  end
end
