require "application_system_test_case"
require_relative "../support/owner_service_catalogue_test_data"

class OwnerTaskPlanTest < ApplicationSystemTestCase
  include OwnerServiceCatalogueTestData

  setup do
    @old_pilot = ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"]
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
    @owner = make_test_owner("task-plan-browser@example.test")
    @workspace, = approved_profile_for(@owner)
    @draft = @workspace.invitation_draft_sessions.create!(
      title: "Synthetic saved task plan", goal: "PRIVATE_GOAL_NOT_IN_PROVIDER_PREVIEW",
      locale: "en", creation_key: SecureRandom.hex(16))
    visit sign_in_path
    fill_in "Email address", with: @owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path
  end

  teardown do
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = @old_pilot
  end

  test "saved composer and floating AI open the same modal with free review and return" do
    assert_no_difference "AiSpendEntry.count" do
      visit owner_invitation_composer_path(draft_id: @draft.id, utm_source: "synthetic")
      assert_selector ".wa-inv-workspace [data-wa-task-plan-link][href]", wait: 10
      parent_url = page.current_url
      page.execute_script("window.__taskPlanParentSentinel = true")
      destination = find(".wa-inv-workspace [data-wa-task-plan-link]")["href"]
      assert_equal task_plan_page_owner_invitation_draft_path(@draft, format: :html), URI.parse(destination).path
      find(".wa-inv-workspace [data-wa-task-plan-link]").click
      assert_selector "dialog.wa-page-dialog[open]"
      within_frame(find(".wa-page-dialog__page")) do
        assert_selector "#owner-task-plan"
        assert_selector "[data-wa-banner='standard'] h1.visually-hidden", visible: :all
        fill_in "task-plan-brief", with: "Draft a fictional next step based on saved metadata."
        click_button "task-plan-review"
        assert_selector "#task-plan-preview .wa-task-plan__card", count: 3
        assert_no_text "PRIVATE_GOAL_NOT_IN_PROVIDER_PREVIEW"
        assert_no_selector "#task-plan-confirm input[type=checkbox]", visible: :all
        assert_selector "#task-plan-confirm input[name='share_approved'][value='0']", visible: :all
        assert_selector "#task-plan-confirm input[name='paid_consent'][value='0']", visible: :all
        assert_selector "#task-plan-confirm button[disabled]"
        find(".wa-task-plan__info summary").click
        assert_selector ".wa-task-plan__info[open] #task-plan-policy"
        click_link I18n.t("task_plan.cancel", locale: :en)
        assert_no_selector "#task-plan-preview"
        click_link I18n.t("task_plan.back", locale: :en)
      end
      assert_no_selector "dialog.wa-page-dialog[open]"
      assert_equal parent_url, page.current_url
      assert page.evaluate_script("window.__taskPlanParentSentinel === true"), "Parent document was reloaded"
      assert_equal @draft.id.to_s, Rack::Utils.parse_query(URI.parse(page.current_url).query).fetch("draft_id")
      find("#owner-ai-dock summary").click
      assert_equal destination, find("#owner-ai-dock [data-wa-task-plan-link]")["href"]
      find("#owner-ai-dock [data-wa-task-plan-link]").click
      assert_selector "dialog.wa-page-dialog[open]"
      within_frame(find(".wa-page-dialog__page")) { assert_selector "#owner-task-plan" }
    end
  end

  test "paid confirmation cancellation is free and approval saves exactly one synthetic result in the same modal" do
    previous_key = ENV["XAI_API_KEY"]
    ENV["XAI_API_KEY"] = "xai-synthetic-browser-test-no-network-key"
    InvitationDraft::SessionBudget.authorize!(@draft, revision: @draft.lock_version, cents: 20, consent: true)
    requests = Queue.new
    payload = Struct.new(:code, :body).new("200", JSON.generate(
      status: "completed", id: "synthetic-task-plan-browser",
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(
        heading: "Synthetic reviewed plan", draft: "Clarify the fictional requirements before agreeing to scope.",
        questions: [], cautions: [], next_step: "Review the proposal.") }] }],
      usage: { input_tokens: 100, output_tokens: 100, total_tokens: 200, cost_in_usd_ticks: 120_000 }))
    http = Object.new
    http.define_singleton_method(:request) { |req| requests << JSON.parse(req.body); payload }
    original_start = Net::HTTP.method(:start)
    # Intercept the provider only; ChromeDriver uses local HTTP independently.
    fake_start = lambda do |host, *args, **kwargs, &block|
      if host == OwnerAi::Composer::ENDPOINT.host
        block.call(http)
      else
        original_start.call(host, *args, **kwargs, &block)
      end
    end
    OwnerIntelligence::Grok.stub(:enabled?, true) do
      IntakeAiQuota.stub(:reserve_call!, true) do
        Net::HTTP.stub(:start, fake_start) do
          visit owner_invitation_composer_path(draft_id: @draft.id)
          find(".wa-inv-workspace [data-wa-task-plan-link][href]", wait: 10).click
          assert_selector "dialog.wa-page-dialog[open]"
          within_frame(find(".wa-page-dialog__page")) do
            assert_selector "#owner-task-plan"
            fill_in "task-plan-brief", with: "Suggest fictional next steps using the reviewed task metadata."
            assert_no_difference "AiSpendEntry.count" do
              click_button "task-plan-review"
              assert_selector "#task-plan-confirm button:not([disabled])"
              assert_selector "#task-plan-review:not([disabled])"
              find("#task-plan-confirm button[type=submit]").click
              assert_selector "dialog.wa-confirm-dialog[open][data-wa-confirm-kind='paid']"
              assert_empty requests
              find("dialog.wa-confirm-dialog [data-wa-page-dialog-target='keepEditing']").click
              assert_no_selector "dialog.wa-confirm-dialog[open]"
              assert_selector "#task-plan-confirm input[name='share_approved'][value='0']", visible: :all
              assert_selector "#task-plan-confirm input[name='paid_consent'][value='0']", visible: :all
              assert_empty requests
            end
            assert_difference "AiSpendEntry.count", 1 do
              find("#task-plan-confirm button[type=submit]").click
              assert_selector "dialog.wa-confirm-dialog[open][data-wa-confirm-kind='paid']"
              find("dialog.wa-confirm-dialog [data-action='wa-page-dialog#confirmDiscard']").click
              assert_selector "#task-plan-result", text: "Synthetic reviewed plan", wait: 15
            end
          end
          assert_selector "dialog.wa-page-dialog[open]"
          assert_selector ".wa-page-dialog__trail [aria-current='page']"
          assert_equal 1, requests.size
          entry = @draft.ai_spend_entries.sole
          assert_equal "settled", entry.status
          assert_equal 120_000, entry.charged_ticks
          refute_includes requests.pop.to_json, "PRIVATE_GOAL_NOT_IN_PROVIDER_PREVIEW"
        end
      end
    end
  ensure
    ENV["XAI_API_KEY"] = previous_key
  end

  test "native reviewed task screen fits mobile and invalidates edited preview" do
    page.current_window.resize_to(390, 844)
    assert_no_difference "AiSpendEntry.count" do
      visit task_plan_page_owner_invitation_draft_path(@draft, format: :html)
      assert_selector "textarea[data-controller='wa-autogrow'][rows='1']"
      fill_in "task-plan-brief", with: "Review the current fictional task and its unknowns."
      click_button "task-plan-review"
      assert_selector "#task-plan-preview"
      assert_selector "#task-plan-confirm button[disabled]"
      [390, 320].each do |width|
        page.current_window.resize_to(width, 844)
        assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1"),
          "Task plan overflow at #{width}px"
      end
      assert_selector "#task-plan-brief:not([readonly])"
      fill_in "task-plan-brief", with: "New fictional question after preview."
      assert_field "task-plan-brief", with: "New fictional question after preview."
      assert_no_selector "#task-plan-preview"
      assert_no_selector "#task-plan-confirm", visible: :all
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end
end
