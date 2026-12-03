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
  test "multi direction selection keeps action scope and situation tied to the right capability" do
    owner = make_test_owner("selection-multi@example.test")
    workspace, _profile, _snapshot, rows = approved_profile_for(owner)
    selection = InvitationDraft::Selection.new(owner: owner, workspace: workspace)
    catalog = selection.catalog(locale: "en")
    first, second = rows
    input = {
      "catalog_digest" => catalog.fetch(:digest), "notes" => "",
      "items" => [
        { "category_id" => "CAP-#{first.id}", "operations" => %w[repair tests],
          "scopes" => %w[single several], "situation" => "existing" },
        { "category_id" => "CAP-#{second.id}", "operations" => ["responsive"],
          "scopes" => ["project"], "situation" => "new" }
      ]
    }
    assert_no_difference "AiSpendEntry.count" do
      attributes = selection.attributes!(input, locale: "ru")
      seed = attributes.fetch(:selection_seed)
      assert_equal "selection_v2", seed.fetch("version")
      assert_equal "owner_proposed_not_client_confirmed", seed.fetch("status")
      assert_equal "Доработка веб-приложения", attributes.fetch(:title)
      %w[ru en hy es].each do |locale|
        title = selection.attributes!(input, locale: locale).fetch(:title)
        assert_includes 2..3, title.split.size
        refute_includes title, "Ruby on Rails"
        refute_includes title, "React"
      end
      single = input.merge("items" => [input.fetch("items").first.merge("operations" => ["repair"])])
      assert_equal "Исправление ошибок", selection.attributes!(single, locale: "ru").fetch(:title)
      assert_includes attributes.fetch(:goal), "React"
      assert_equal 2, seed.fetch("items").size
      assert_equal attributes, selection.attributes!(input.merge("items" => input.fetch("items").reverse), locale: "ru")
      [
        input.fetch("items") + [input.fetch("items").first],
        [input.fetch("items").first.merge("operations" => ["responsive"])],
        [input.fetch("items").first.merge("scopes" => %w[unknown single])],
        [input.fetch("items").first.merge("category_id" => "CAP-99999999")],
        [input.fetch("items").first.merge("scopes" => [])]
      ].each do |bad_items|
        assert_raises(InvitationDraftSession::Invalid) do
          selection.attributes!(input.merge("items" => bad_items), locale: "ru")
        end
      end
    end
  end

  test "optional action facets stay independent and canonical without changing legacy v2" do
    owner = make_test_owner("selection-action-details@example.test")
    workspace, _profile, _snapshot, rows = approved_profile_for(owner)
    selection = InvitationDraft::Selection.new(owner: owner, workspace: workspace)
    catalog = selection.catalog(locale: "en")
    item = { "category_id" => "CAP-#{rows.first.id}", "operations" => %w[repair tests],
      "scopes" => ["several"], "situation" => "existing" }
    input = { "catalog_digest" => catalog.fetch(:digest), "notes" => "", "items" => [item] }
    legacy = selection.attributes!(input, locale: "en")
    assert_equal legacy, selection.attributes!(input.merge("items" => [item.merge("action_details" => {})]), locale: "en")
    refute legacy.fetch(:selection_seed).fetch("items").first.key?("action_details")

    details = { "repair" => { "scope" => "single", "situation" => "existing" },
      "tests" => { "scope" => "unknown", "situation" => "new" } }
    detailed = input.merge("items" => [item.merge("action_details" => details)])
    assert_no_difference "AiSpendEntry.count" do
      result = selection.attributes!(detailed, locale: "en")
      stored = result.fetch(:selection_seed).fetch("items").first
      assert_equal "selection_v2", result.fetch(:selection_seed).fetch("version")
      assert_equal details, stored.fetch("action_details")
      assert_equal ["several"], stored.fetch("scopes")
      assert_equal "existing", stored.fetch("situation")
      assert_equal legacy.fetch(:title), result.fetch(:title)
      projection = InvitationDraft::Selection.action_detail_projection(result.fetch(:selection_seed), locale: "en")
      assert_equal 1, projection.size
      assert_equal "Ruby on Rails", projection.first.fetch(:category)
      assert_equal [
        { operation: I18n.t("invitation_selection.operations.repair", locale: "en"),
          scope: I18n.t("invitation_selection.scopes.single", locale: "en"),
          situation: I18n.t("invitation_selection.situations.existing", locale: "en") },
        { operation: I18n.t("invitation_selection.operations.tests", locale: "en"),
          scope: I18n.t("invitation_selection.scopes.unknown", locale: "en"),
          situation: I18n.t("invitation_selection.situations.new", locale: "en") }
      ], projection.first.fetch(:actions)
      assert_equal projection, InvitationDraft::Selection.action_detail_projection(
        result.fetch(:selection_seed).merge("catalog_digest" => "f" * 64), locale: "en")
      assert_empty InvitationDraft::Selection.action_detail_projection(legacy.fetch(:selection_seed), locale: "en")
      reordered = details.to_a.reverse.to_h.transform_values { |d| d.to_a.reverse.to_h }
      assert_equal result, selection.attributes!(input.merge("items" => [item.merge("operations" => %w[tests repair],
        "action_details" => reordered)]), locale: "en")
      partial = selection.attributes!(input.merge("items" => [item.merge("action_details" => { "tests" => { "scope" => "unknown" } })]), locale: "en")
      assert_equal({ "tests" => { "scope" => "unknown" } }, partial.fetch(:selection_seed).fetch("items").first.fetch("action_details"))
      [
        nil, [], { "forms" => { "scope" => "single" } }, { "repair" => {} },
        { "repair" => { "scope" => "invalid" } }, { "repair" => { "scope" => ["single"] } },
        { "repair" => { "situation" => "invalid" } }, { "repair" => { "situation" => nil } },
        { "repair" => { "hours" => 5 } }, { "repair" => "single" }
      ].each do |bad|
        assert_raises(InvitationDraftSession::Invalid) do
          selection.attributes!(input.merge("items" => [item.merge("action_details" => bad)]), locale: "en")
        end
      end
    end
  end

  test "display titles distinguish saved work without changing canonical titles or identity" do
    owner = make_test_owner("selection-display-title@example.test")
    workspace, _profile, _snapshot, rows = approved_profile_for(owner)
    selection = InvitationDraft::Selection.new(owner: owner, workspace: workspace)
    catalog = selection.catalog(locale: "en")
    item = { "category_id" => "CAP-#{rows.first.id}", "operations" => %w[repair tests],
      "scopes" => ["single"], "situation" => "existing",
      "action_details" => { "repair" => { "focus" => "errors" }, "tests" => { "focus" => "unit" } } }
    input = { "catalog_digest" => catalog.fetch(:digest), "items" => [item], "notes" => "Private synthetic note" }
    klass = InvitationDraft::Selection
    assert_no_difference "AiSpendEntry.count" do
      attrs = selection.attributes!(input, locale: "en")
      draft = workspace.invitation_draft_sessions.create!(attrs.merge(creation_key: SecureRandom.hex(16)))
      before = draft.attributes.deep_dup
      assert_equal "Web application improvements", draft.title
      assert_equal "Bug fixes (Runtime errors) · Application testing (Unit tests)", draft.display_title
      assert_equal draft.display_title, draft.private_projection.fetch(:display_title)
      assert_equal before, draft.reload.attributes
      other = item.merge("action_details" => { "repair" => { "focus" => "performance" }, "tests" => { "focus" => "system" } })
      %w[en ru hy es].each do |locale|
        first = selection.attributes!(input, locale: locale).fetch(:selection_seed)
        second = selection.attributes!(input.merge("items" => [other]), locale: locale).fetch(:selection_seed)
        label = klass.display_title(first, locale: locale)
        assert_includes label, klass.focus_label("repair", "errors", locale: locale)
        refute_equal label, klass.display_title(second, locale: locale)
        refute_includes label, "Private synthetic note"
        refute_includes label, "Ruby on Rails"
        reordered = first.merge("items" => first.fetch("items").map { |row| row.merge("operations" => row.fetch("operations").reverse) })
        assert_equal label, klass.display_title(reordered, locale: locale)
      end
      # Use two distinct, catalog-valid capabilities and the production
      # normalizer, not duplicated synthetic source hashes or implicit merges.
      second_item = { "category_id" => "CAP-#{rows.last.id}", "operations" => %w[repair tests],
        "scopes" => ["single"], "situation" => "existing" }
      cases = [
        [{ "repair" => { "focus" => "errors" }, "tests" => { "focus" => "unit" } },
          "Bug fixes (Runtime errors) · Application testing (Unit tests)"],
        [{ "repair" => { "focus" => "unknown" }, "tests" => { "focus" => "unit" } },
          "Bug fixes · Application testing (Unit tests)"],
        [{ "repair" => { "focus" => "performance" }, "tests" => { "focus" => "system" } },
          "Bug fixes · Application testing"],
        [{ "repair" => { "scope" => "single" } }, "Bug fixes · Application testing"],
        [{}, "Bug fixes · Application testing"],
        [nil, "Bug fixes · Application testing"]
      ]
      cases.each do |details, expected|
        other_item = second_item.dup
        other_item["action_details"] = details unless details.nil?
        seed = selection.attributes!(input.merge("items" => [item, other_item]), locale: "en").fetch(:selection_seed)
        assert_equal 2, seed.fetch("items").map { |row| row.fetch("source").fetch("id") }.uniq.size
        second_source = seed.fetch("items").find { |row| row.fetch("source").fetch("id") == second_item.fetch("category_id") }
        if details.nil? || details.empty?
          refute second_source.key?("action_details")
        else
          assert_equal details, second_source.fetch("action_details")
        end
        assert_equal expected, klass.display_title(seed, locale: "en")
        assert_equal expected, klass.display_title(seed.merge("items" => seed.fetch("items").reverse), locale: "en")
      end
      unrelated = second_item.merge("operations" => ["responsive"])
      seed = selection.attributes!(input.merge("items" => [item, unrelated]), locale: "en").fetch(:selection_seed)
      assert_equal "Bug fixes (Runtime errors) · Responsive interface · Application testing (Unit tests)", klass.display_title(seed, locale: "en")
      assert_nil klass.display_title({}, locale: "en")
    end
  end

  test "operation focus is optional localized and validated against its own action" do
    owner = make_test_owner("selection-action-focus@example.test")
    workspace, _profile, _snapshot, rows = approved_profile_for(owner)
    selection = InvitationDraft::Selection.new(owner: owner, workspace: workspace)
    klass = InvitationDraft::Selection
    assert_equal klass::OPERATIONS.values.flatten.uniq.sort, klass::ACTION_FOCUS.keys.sort
    %w[en ru es hy].each do |locale|
      klass::ACTION_FOCUS.each_key do |operation|
        assert_equal 4, klass.focus_options(operation).size
        klass.focus_options(operation).each do |id|
          assert klass.focus_label(operation, id, locale: locale).present?
        end
      end
      assert selection.catalog(locale: locale).fetch(:focus_label).present?
    end
    catalog = selection.catalog(locale: "en")
    rails = catalog.fetch(:categories).find { |category| category.fetch(:id) == "CAP-#{rows.first.id}" }
    repair = rails.fetch(:operations).find { |operation| operation.fetch(:id) == "repair" }
    assert_equal %w[behavior errors performance unknown], repair.fetch(:focus_options).map { |option| option.fetch(:id) }
    item = { "category_id" => rails.fetch(:id), "operations" => %w[repair tests],
      "scopes" => ["several"], "situation" => "existing" }
    input = { "catalog_digest" => catalog.fetch(:digest), "notes" => "", "items" => [item] }
    old = selection.attributes!(input, locale: "en")
    details = { "repair" => { "focus" => "errors" }, "tests" => { "scope" => "single", "focus" => "unknown" } }
    assert_no_difference "AiSpendEntry.count" do
      result = selection.attributes!(input.merge("items" => [item.merge("action_details" => details)]), locale: "en")
      seed = result.fetch(:selection_seed)
      assert_equal details, seed.fetch("items").first.fetch("action_details")
      assert_equal old.fetch(:title), result.fetch(:title)
      assert_equal old.fetch(:goal), result.fetch(:goal)
      assert_equal old, selection.attributes!(input.merge("items" => [item.merge("action_details" => {})]), locale: "en")
      actions = klass.action_detail_projection(seed, locale: "en").first.fetch(:actions)
      assert_equal "Runtime errors", actions.first.fetch(:focus)
      assert_nil actions.first.fetch(:scope)
      assert_equal klass.focus_label("tests", "unknown", locale: "en"), actions.last.fetch(:focus)
      assert_equal result, selection.attributes!(input.merge("items" => [item.merge("action_details" => details.to_a.reverse.to_h)]), locale: "en")
      ["unit", "", nil, ["errors"], { "id" => "errors" }].each do |bad|
        assert_raises(InvitationDraftSession::Invalid) do
          selection.attributes!(input.merge("items" => [item.merge("action_details" => { "repair" => { "focus" => bad } })]), locale: "en")
        end
      end
    end
  end
end
