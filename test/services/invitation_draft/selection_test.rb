require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class InvitationDraftSelectionTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData

  test "approved capabilities determine distinct operation sets and conditional mode" do
    owner = make_test_owner("selection-owner@example.test")
    workspace, profile, snapshot, rows = approved_profile_for(owner)
    profile.professional_capabilities.create!(snapshot_version: snapshot.version, domain: "vue",
      delivery_mode: "excluded", experience_claim: "new_to_me", evidence_status: "unverified",
      willingness: "not_interested", privacy_scope: "private", review_required: true)
    service = InvitationDraft::Selection.new(owner: owner, workspace: workspace)
    en = service.catalog(locale: "en")
    ru = service.catalog(locale: "ru")
    assert_equal en.fetch(:digest), ru.fetch(:digest)
    assert_equal rows.map { |row| "CAP-#{row.id}" }.sort, en.fetch(:categories).map { |row| row.fetch(:id) }.sort
    rails = en.fetch(:categories).find { |row| row.fetch(:id) == "CAP-#{rows.first.id}" }
    react = en.fetch(:categories).find { |row| row.fetch(:id) == "CAP-#{rows.last.id}" }
    assert_includes rails.fetch(:operations).map { |row| row.fetch(:id) }, "forms"
    assert_includes react.fetch(:operations).map { |row| row.fetch(:id) }, "responsive"
    assert_match(/AI-assisted/, react.fetch(:mode))
    %w[en ru es hy].each { |locale| assert_equal 2, service.catalog(locale: locale).fetch(:categories).size }
    assert_no_difference "AiSpendEntry.count" do
      data = service.attributes!({ "catalog_digest" => en.fetch(:digest), "category_id" => rails.fetch(:id),
        "operations" => ["repair"], "scope" => "unknown", "situation" => "existing", "notes" => "", "title" => "" }, locale: "ru")
      assert_equal "unknown", data.fetch(:selection_seed).fetch("scope")
      assert_includes data.fetch(:title), "Ruby on Rails"
      refute_includes JSON.generate(data), "Fictional conditional work"
    end
  end
  test "only current published service versions appear and their selected scope is bound" do
    owner = make_test_owner("selection-services@example.test")
    workspace, _profile, _snapshot, rows = approved_profile_for(owner)
    catalogue = OwnerServices::Catalogue.new(workspace: workspace)
    offer = catalogue.create_draft!(service_fields(rows.first))
    draft = offer.draft_version
    selection = -> { InvitationDraft::Selection.new(owner: owner, workspace: workspace) }
    refute selection.call.catalog(locale: "en").fetch(:categories).any? { |row| row.fetch(:id).start_with?("SVC-") }
    approved = catalogue.approve!(offering: offer, version: draft.version, digest: draft.digest, confirmed: true)
    refute selection.call.catalog(locale: "en").fetch(:categories).any? { |row| row.fetch(:id).start_with?("SVC-") }
    catalogue.publish!(offering: offer, version_id: approved.id, digest: approved.digest, confirmed: true, owner: owner)
    current = selection.call
    data = current.catalog(locale: "en")
    id = "SVC-#{approved.id}"
    assert_includes data.fetch(:categories).map { |row| row.fetch(:id) }, id
    attrs = current.attributes!({ "catalog_digest" => data.fetch(:digest), "category_id" => id,
      "operations" => ["repair"], "scope" => "single", "situation" => "existing", "notes" => "", "title" => "" }, locale: "en")
    source = attrs.fetch(:selection_seed).fetch("source")
    assert_equal approved.included_scope, source.fetch("service_scope")
    assert_equal approved.digest, source.fetch("service_digest")
    session = workspace.invitation_draft_sessions.create!(attrs.merge(creation_key: "f" * 32))
    assert_nil InvitationDraft::Selection.verify_current!(owner: owner, draft: session)
    catalogue.unpublish!(offering: offer, owner: owner, confirmed: true)
    assert_raises(InvitationDraft::Context::Unavailable) do
      InvitationDraft::Selection.verify_current!(owner: owner, draft: session)
    end
  end
end
