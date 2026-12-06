require "application_system_test_case"
require_relative "../support/owner_service_catalogue_test_data"

class OwnerCatalogueCopilotBrowserTest < ApplicationSystemTestCase
  include OwnerServiceCatalogueTestData

  test "owner opens private catalogue copilot without making an AI call or changing offers" do
    owner = make_test_owner("copilot-browser@example.test")
    workspace, _profile, _snapshot, capabilities = approved_profile_for(owner)
    offering = OwnerServices::Catalogue.new(workspace: workspace).create_draft!(
      service_fields(capabilities.first)
    )
    visit sign_in_path
    fill_in "Email address", with: owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path

    visit owner_services_path
    find(".wa-services__tools > summary").click
    click_link "AI catalogue review"
    assert_current_path owner_catalogue_ai_path
    assert_selector "#owner-catalogue-copilot"
    assert_text "No review yet"
    assert_equal 0, AiSpendEntry.count
    assert offering.reload.draft_version

    [390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 900)
      bounds = page.evaluate_script("({page: document.documentElement.scrollWidth, viewport: innerWidth})")
      assert_operator bounds["page"], :<=, bounds["viewport"] + 1
    end
  ensure
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  test "bulk application of stored synthetic recommendations requires explicit approval" do
    owner = make_test_owner("copilot-bulk-browser@example.test")
    workspace, profile, _, capabilities = approved_profile_for(owner)
    offering = OwnerServices::Catalogue.new(workspace: workspace).create_draft!(service_fields(capabilities.first))
    basis = offering.draft_version
    original_title = basis.title
    recommendation = OwnerServices::CatalogueCopilot::AUDIT_FIELDS.to_h { |field| [field, basis.public_send(field)] }
    recommendation.merge!("offering_id" => offering.id, "base_version" => basis.version,
                          "base_digest" => basis.digest, "title" => "Synthetic revised service title",
                          "rationale" => "Synthetic editorial revision", "risk_flags" => [])
    entry = profile.ai_spend_entries.create!(
      operation: OwnerServices::CatalogueCopilot::OPERATION,
      model: OwnerServices::CatalogueCopilot::MODEL,
      request_digest: SecureRandom.hex(32), status: "settled",
      reserved_ticks: 0, charged_ticks: 0, result: { "recommendations" => [recommendation] }
    )

    visit sign_in_path
    fill_in "Email address", with: owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path
    visit owner_catalogue_ai_path
    selector = "form[action='#{apply_all_owner_catalogue_ai_path}'] button"
    find(selector).click
    assert_selector "dialog.wa-confirm-dialog[open][data-wa-confirm-kind='bulk']"
    find("dialog.wa-confirm-dialog [data-action='wa-page-dialog#cancelDiscard']").click
    assert_no_selector "dialog.wa-confirm-dialog[open]"
    assert_equal original_title, offering.reload.draft_version.title
    find(selector).click
    assert_selector "dialog.wa-confirm-dialog[open]"
    find("dialog.wa-confirm-dialog [data-action='wa-page-dialog#confirmDiscard']").click
    assert_no_selector selector
    assert_equal "Synthetic revised service title", offering.reload.draft_version.title
    assert_nil offering.approved_version
    assert_nil offering.published_version
    assert_equal [entry.id], profile.ai_spend_entries.pluck(:id)
  end

end
