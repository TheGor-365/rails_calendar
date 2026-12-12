require "application_system_test_case"
require_relative "../support/owner_service_catalogue_test_data"

class InvitationWorkspaceBrowserTest < ApplicationSystemTestCase
  include OwnerServiceCatalogueTestData

  setup do
    @previous_pilot = ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"]
    @previous_key = ENV["XAI_API_KEY"]
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
    ENV["XAI_API_KEY"] = "xai-synthetic-test-only-no-network-key"
    @owner = make_test_owner("workspace-composer@example.test")
    @workspace, @profile, = approved_profile_for(@owner)
  end

  teardown do
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = @previous_pilot
    ENV["XAI_API_KEY"] = @previous_key
  end

  test "composer reviews exact recipient document and sends only after branded confirmation" do
    client = make_test_client("composer-recipient@example.test")
    draft = @workspace.invitation_draft_sessions.create!(
      creation_key: SecureRandom.hex(16), title: "Synthetic addressed delivery", goal: "Review a synthetic form\nRecipient email: #{client.email}", locale: "en", state: "ready")
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace,
      allow_private_classifications: true)
    row = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version,
      context: context, payload: { "title" => draft.title, "blocks" => [{
        "id" => "R-1", "section" => "scope", "status" => "proposed",
        "human" => "Repair the synthetic form.", "technical" => "Review Rails validation.", "evidence_ids" => []
      }, {
        "id" => "R-2", "section" => "acceptance", "status" => "proposed",
        "human" => "Check the result.", "technical" => "Verify invalid inputs.", "evidence_ids" => []
      }] })
    visit sign_in_path
    fill_in "Email address", with: @owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path
    visit owner_invitation_composer_path(draft_id: draft.id)
    assert_current_path owner_invitation_composer_path(draft_id: draft.id)
    assert_selector ".wa-inv-workspace[aria-busy='false']"
    assert_button "Send", disabled: true
    assert_selector ".wa-inv-workspace__document-card .wa-inv-workspace__requirement", count: 1
    assert_selector ".wa-inv-workspace__document-card .wa-inv-workspace__requirement", count: 4, visible: :all
    assert_selector ".wa-inv-workspace__document-source:not([open])", count: 1
    assert_no_selector "[data-wa-invitation-workspace-target='clientDoc']"
    geometry = page.evaluate_script(<<~JS)
      (() => {
        return Array.from(document.querySelectorAll(".wa-inv-workspace__perspectives label")).filter(el => el.getClientRects().length).map(el => {
          const box = el.getBoundingClientRect();
          const tile = el.querySelector(".wa-record-row__icon").getBoundingClientRect();
          const icon = el.querySelector(".bi").getBoundingClientRect();
          return { width: tile.width, height: tile.height,
            tileCenter: Math.abs(tile.x + tile.width / 2 - box.x - box.width / 2),
            iconCenter: Math.abs(icon.x + icon.width / 2 - tile.x - tile.width / 2) };
        });
      })()
    JS
    assert_equal 2, geometry.length
    geometry.each do |item|
      assert_operator item["width"], :>=, 36
      assert_operator item["height"], :>=, 36
      assert_operator item["tileCenter"], :<=, 2
      assert_operator item["iconCenter"], :<=, 2
    end
    within("[data-wa-invitation-workspace-target='ownerDoc']") do
      assert_text "Review Rails validation."
      assert_selector ".ws-owner-skill-chip", text: "Rails"
      assert_selector ".wa-inv-workspace__reader-position", text: "1 / 2"
      find("button[aria-label='Next section']").click
      assert_text "Verify invalid inputs."
      assert_no_text "Review Rails validation."
      assert_selector ".wa-inv-workspace__reader-position", text: "2 / 2"
      find("button[aria-label='Previous section']").click
      assert_text "Review Rails validation."
      assert_selector ".wa-inv-workspace__secondary:not([open])"
      assert_no_text "Repair the synthetic form."
      find("summary", text: "Customer outcome").click
      assert_text "Repair the synthetic form."
      find("summary", text: "Customer outcome").click
      assert_no_selector ".wa-inv-workspace__secondary[open]"
    end
    within("[data-wa-invitation-workspace-target='ownerDoc']") do
      assert_selector ".wa-inv-workspace__private-note", count: 1
      assert_selector ".wa-inv-workspace__private-note textarea[rows='1'][maxlength='200'][data-wa-autogrow-smooth-value='true']"
      fill_in "Private note · only you", with: "Check concurrency in the staging copy."
      assert_text "Unsaved note"
      find("button[aria-label='Next section']").click
      find("button[aria-label='Previous section']").click
      assert_field "Private note · only you", with: "Check concurrency in the staging copy."
      assert_difference "InvitationDraftNoteRevision.count", 1 do
        click_button "Save note"
        assert_text "Saved"
      end
      assert_field "Private note · only you", with: "Check concurrency in the staging copy."
      fill_in "Private note · only you", with: "Do not persist this edit"
      click_button "Discard edit"
      assert_field "Private note · only you", with: "Check concurrency in the staging copy."
    end
    visit owner_invitation_composer_path(draft_id: draft.id)
    assert_selector ".wa-inv-workspace[aria-busy='false']"
    within("[data-wa-invitation-workspace-target='ownerDoc']") do
      assert_field "Private note · only you", with: "Check concurrency in the staging copy."
      assert_no_text "Unsaved note"
    end
    find("label[for='inv-preview-client']").click
    assert_no_selector "[data-wa-invitation-workspace-target='clientDoc'] .wa-inv-workspace__private-note", visible: :all
    assert_no_selector "[data-wa-invitation-workspace-target='ownerDoc']"
    within("[data-wa-invitation-workspace-target='clientDoc']") do
      assert_selector "h5", text: "R-1 · Scope"
      assert_selector ".wa-inv-workspace__requirement-state", text: "Proposed"
      assert_text "Repair the synthetic form."
      assert_no_text "Review Rails validation."
      assert_no_selector ".ws-owner-skill-chip"
      find("summary", text: "Technical approach").click
      assert_text "Review Rails validation."
      assert_selector ".ws-owner-skill-chip", text: "Rails"
      find("summary", text: "Technical approach").click
      assert_no_selector ".wa-inv-workspace__secondary[open]"
      find("summary", text: "Exact document and revision digest").click
      assert_selector ".wa-inv-workspace__paper", text: row.package_digest
      assert_selector ".wa-inv-workspace__paper-section", count: 2
      assert_no_selector ".wa-inv-workspace__document-source pre"
      assert_selector ".wa-inv-workspace__paper h6", text: "Customer outcome"
      assert_button "Download"
    end
    page.execute_script(<<~JS)
      window.waOriginalPrint = window.print;
      window.print = () => {
        const sheet = document.querySelector("body > .wa-document-print-sheet");
        window.waPrinted = { sections: sheet.querySelectorAll(".wa-inv-workspace__paper-section").length,
          text: sheet.textContent, controls: sheet.querySelectorAll("pre, button, input, form").length,
          active: document.body.classList.contains("wa-document-printing") };
        window.dispatchEvent(new Event("afterprint"));
      };
    JS
    begin
      within("[data-wa-invitation-workspace-target='clientDoc'] .wa-inv-workspace__paper") { click_button "PDF" }
      printed = page.evaluate_script("window.waPrinted")
      assert_equal 2, printed.fetch("sections")
      assert_equal 0, printed.fetch("controls")
      assert_equal true, printed.fetch("active")
      assert_includes printed.fetch("text"), row.package_digest
      assert_no_selector ".wa-document-print-sheet", visible: :all
      assert_no_selector "body.wa-document-printing", visible: :all
    ensure
      page.execute_script("window.print = window.waOriginalPrint; delete window.waPrinted;")
    end
    assert_field "Recipient email", with: client.email
    assert_selector ".wa-inv-workspace__delivery-actions button", count: 2
    assert_equal "rails_bugfix", page.evaluate_script("document.querySelector('#inv-delivery-category').value")
    # White Atlas enhances the native select into a visible combobox.
    # Exercise the real control and assert the canonical value, not a hidden
    # select interaction or a synthetic value change.
    category_label = page.evaluate_script("document.querySelector('#inv-delivery-category option[value=rails_bugfix]').textContent.trim()")
    find("#inv-delivery-category + button.rc-select-trigger[role='combobox']").click
    find(".rc-select-menu:not([hidden]) [role='option']", text: category_label, exact_text: true).click
    assert_equal "rails_bugfix", page.evaluate_script("document.querySelector('#inv-delivery-category').value")
    assert_no_difference ["ClientRequestInvitation.count", "AiSpendEntry.count"] do
      click_button "Review recipient and document"
      assert_selector "[data-wa-invitation-workspace-target='deliveryDocument']", text: "Repair the synthetic form."
      assert_no_selector "[data-wa-invitation-workspace-target='deliveryReview'] input[type=checkbox]", visible: :all
      assert_button "Send", disabled: false
      click_button "Send"
      within("dialog.wa-confirm-dialog[open][data-wa-confirm-kind='send']") do
        assert_selector "button.rc-action--primary", text: "Send"
        assert_no_selector "button.rc-action--danger"
        assert_text client.email
        assert_text "This is not a contract."
        click_button "Cancel"
      end
      assert_no_selector "dialog.wa-confirm-dialog[open]"
      click_button "Send"
      assert_selector "dialog.wa-confirm-dialog[open]"
      page.execute_script("document.querySelector('#inv-delivery-email').value = 'changed@example.test'")
      within("dialog.wa-confirm-dialog[open]") { click_button "Send" }
      assert_no_selector "dialog.wa-confirm-dialog[open]"
      fill_in "Recipient email", with: client.email
      click_button "Review recipient and document"
      assert_button "Send", disabled: false
    end
    assert_no_difference "AiSpendEntry.count" do
      assert_difference "ClientRequestInvitation.count", 1 do
        click_button "Send"
        within("dialog.wa-confirm-dialog[open]") { click_button "Send" }
        assert_link "Open invitation"
      end
    end
    invitation = @workspace.client_request_invitations.find_by!(invitation_draft_revision_id: row.id)
    assert_equal client.id, invitation.recipient_user_id
    assert_button "Send", disabled: true
    [390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 932)
      bounds = page.evaluate_script("({page:document.documentElement.scrollWidth,viewport:innerWidth})")
      assert_operator bounds["page"], :<=, bounds["viewport"] + 1
    end
  ensure
    page.driver.browser.manage.window.resize_to(1440, 900)
  end

  test "single page prepares and refines a document pair, reloads without paid requests" do
    calls = []
    inputs = []
    package = { "title" => "Repair form", "blocks" => [{
      "id" => "R-1", "section" => "functions", "status" => "proposed",
      "human" => "Restore form", "technical" => "Check Rails controller",
      "evidence_ids" => []
    }] }
    edited = Marshal.load(Marshal.dump(package))
    edited["blocks"].first["technical"] = "Check Rails controller and Turbo"
    edited["blocks"].first["human"] = "Restore form and live updates"
    handler = lambda do |request|
      body = JSON.parse(request.body)
      purpose = body.fetch("text").fetch("format").fetch("name")
      calls << purpose
      inputs << JSON.parse(body.fetch("input").last.fetch("content"))
      result = case purpose
      when InvitationDraft::Discovery::VERSION
        { "questions" => [{ "id" => "Q-1", "text" => "Which symptom?", "options" => ["Save", "Validate"], "multiple" => false },
          { "id" => "Q-2", "text" => "Which checks?", "options" => ["Unit tests", "System tests"], "multiple" => true }] }
      when InvitationDraft::Composition::VERSION then package
      when InvitationDraft::Refinement::VERSION then edited
      else raise "Unexpected AI operation"
      end
      Struct.new(:code, :body).new("200", JSON.generate(
        status: "completed", id: "browser-composer-#{calls.size}",
        output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(result) }] }],
        usage: { input_tokens: 100, output_tokens: 80, cost_in_usd_ticks: 100_000 }
      ))
    end
    http = Object.new
    http.define_singleton_method(:request) { |request| handler.call(request) }
    original = Net::HTTP.method(:start)
    network = lambda do |host, *args, **kwargs, &block|
      if host == OwnerIntelligence::Grok::ENDPOINT.host
        block.call(http)
      else
        original.call(host, *args, **kwargs, &block)
      end
    end

    visit sign_in_path
    fill_in "Email address", with: @owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path
    OwnerIntelligence::Grok.stub(:enabled?, true) do
      Net::HTTP.stub(:start, network) do
        visit owner_invitation_composer_path
        assert_selector ".wa-inv-workspace[aria-busy='false']"
        assert_empty calls
        assert_no_selector "#proposal_seed_goal"
        assert_no_selector "input[name='demo_consent']"
        assert_selector "[data-wa-banner='standard']"
        assert_no_selector "select[data-rc-select-native]", visible: :all
        assert_no_selector "#inv-workspace-resume", visible: :all
        assert_no_selector "#inv-workspace-title", visible: :all
        assert_no_selector "[data-wa-invitation-workspace-target='draftHistory']", visible: true
        assert_no_selector "[data-wa-invitation-workspace-target='status']", text: "Saved"
        assert_selector ".wa-inv-workspace__rubric", text: "Backend development"
        assert_selector ".wa-inv-workspace__rubric", text: "Frontend & interfaces"
        find(".wa-inv-workspace__choice", text: "Ruby on Rails").click
        find(".wa-inv-workspace__choice", text: "React").click
        within("[data-wa-invitation-workspace-target='operations']") do
          within(find("fieldset", text: "Ruby on Rails")) do
            check "Fix a bug"
            check "Tests"
          end
          within(find("fieldset", text: "React")) { check "Responsive layout" }
        end
        within("[data-wa-invitation-workspace-target='scopes']") do
          within(find("fieldset", text: "Ruby on Rails")) do
            check "One bounded task"
            check "Several related tasks"
          end
          within(find("fieldset", text: "React")) { check "Project / staged work" }
        end
        within("[data-wa-invitation-workspace-target='situations']") do
          within(find("fieldset", text: "Ruby on Rails")) { choose "Existing system" }
          within(find("fieldset", text: "React")) { choose "New project" }
        end
        find("summary", text: "Action details", exact_text: true).click
        within("[data-wa-invitation-workspace-target='actionDetails']") do
          within(find("fieldset.wa-inv-workspace__facet", text: "Ruby on Rails")) do
            within("[data-operation-id='repair']") do
              within("[data-action-facet='scope']") { choose "One bounded task" }
              within("[data-action-facet='situation']") { choose "Existing system" }
              within("[data-action-facet='focus']") { choose "Runtime errors" }
            end
            within("[data-operation-id='tests']") do
              within("[data-action-facet='scope']") { choose "Several related tasks" }
              within("[data-action-facet='focus']") { choose "System tests" }
            end
          end
        end
        within("[data-wa-invitation-workspace-target='operations']") do
          within(find("fieldset", text: "Ruby on Rails")) { uncheck "Tests" }
        end
        assert_no_selector "[data-operation-id='tests']", visible: true
        within("[data-wa-invitation-workspace-target='operations']") do
          within(find("fieldset", text: "Ruby on Rails")) { check "Tests" }
        end
        within("[data-operation-id='tests'] [data-action-facet='scope']") do
          assert_selector "input[value='several']:checked"
        end
        within("[data-operation-id='tests'] [data-action-facet='focus']") do
          assert_selector "input[value='system']:checked"
        end
        assert_selector ".rc-select-trigger[role='combobox']"
        assert_selector ".wa-inv-workspace__settings > section", count: 2
        find("summary", text: "Optional corrections and notes").click
        fill_in "Clarifications (optional)", with: "Synthetic QA note; no client data."
        assert_composer_icon_spacing
        [390, 320, 1440].each do |width|
          page.driver.browser.manage.window.resize_to(width, 900)
          bounds = page.evaluate_script("({page:document.documentElement.scrollWidth,viewport:innerWidth})")
          assert_operator bounds["page"], :<=, bounds["viewport"] + 1
        end
        initial_unread = Activity::Inbox.unread_for(owner: @owner).count
        page.execute_script("window.__taskCommitSignals = 0; window.addEventListener('wa:saved-task-committed', () => window.__taskCommitSignals++)")
        click_button "Continue"
        assert_selector ".wa-inv-workspace[aria-busy='false']"
        assert_selector "[data-wa-badge='owner_activity']", text: (initial_unread + 1).to_s, exact_text: true
        assert_equal 1, page.evaluate_script("window.__taskCommitSignals")
        assert_text "Authorization required"
        assert_selector ".wa-inv-workspace__summary-grid > article", count: 2
        assert_selector "[data-wa-invitation-workspace-target='savedTitle']", text: "##{@workspace.invitation_draft_sessions.last.id} · Bug fixes (Runtime errors) · Responsive interface · Application testing (System tests)", exact_text: true
        within(".wa-inv-workspace__work-summary") do
          assert_selector "table tbody tr", count: 2
          within(find("table tbody tr", text: "Ruby on Rails")) do
            assert_text "Fix a bug"
            assert_text "Tests"
            assert_text "Existing system"
          end
          within(".wa-inv-workspace__work-metrics") do
            assert_equal ["2", "3", "3"], all(".wa-inv-workspace__metric-value").map(&:text)
          end
          assert_selector ".wa-inv-workspace__breakdown-card", count: 3
        end
        within(find(".wa-inv-workspace__summary-grid > article", text: "Ruby on Rails")) do
          assert_text "Fix a bug"
          assert_text "Tests"
          assert_text "Several related tasks"
          assert_text "Existing system"
        end
        within(find(".wa-inv-workspace__summary-grid > article", text: "React")) do
          assert_text "Responsive layout"
          assert_text "Project / staged work"
          assert_text "New project"
        end
        assert_selector ".wa-inv-workspace__summary-notes", text: "Synthetic QA note; no client data."
        assert_selector "[data-wa-invitation-workspace-target='budgetStatus'] .wa-inv-workspace__metric", count: 4
        assert_composer_icon_spacing
        assert_empty calls
        # Restore the existing task, cancel a local change, then save an
        # explicit edit under the same identity. No provider call is involved.
        saved = @workspace.invitation_draft_sessions.last
        original_seed = saved.selection_seed.deep_dup
        original_revision = saved.lock_version
        click_button "Edit task"
        assert_selector "[data-wa-invitation-workspace-target='selectionEditTitle']", text: "Editing saved task — ##{saved.id} · Bug fixes (Runtime errors) · Responsive interface · Application testing (System tests)", exact_text: true
        assert_selector "[data-wa-invitation-workspace-target='recoveryStatus']", text: "Recovery ready"
        assert_no_button "Authorize and continue"
        assert_no_button "New draft"
        assert_selector "[data-wa-invitation-workspace-target='categories'] input:checked", count: 2
        assert_selector "[data-wa-invitation-workspace-target='operations'] input:checked", count: 3
        assert_selector "[data-wa-invitation-workspace-target='scopes'] input:checked", count: 3
        assert_selector "[data-wa-invitation-workspace-target='situations'] input:checked", count: 2
        assert_selector "[data-operation-id='repair'] [data-action-facet='focus'] input[value='errors']:checked"
        assert_selector "[data-operation-id='tests'] [data-action-facet='focus'] input[value='system']:checked"
        assert_field "Clarifications (optional)", with: "Synthetic QA note; no client data."
        assert_equal "en", find("#inv-workspace-language", visible: :all).value
        assert page.evaluate_script("window.dispatchEvent(new Event('beforeunload', {cancelable:true}))")
        fill_in "Clarifications (optional)", with: "Discard this synthetic edit"
        refute page.evaluate_script("window.dispatchEvent(new Event('beforeunload', {cancelable:true}))")
        click_link "Draft history"
        within("dialog.wa-confirm-dialog[open]") do
          assert_text "Unsaved changes"
          assert_text "Unsaved task changes will be lost"
          click_button "Keep editing"
        end
        assert_no_selector "dialog.wa-confirm-dialog[open]"
        assert_current_path owner_invitation_composer_path, ignore_query: true
        assert_field "Clarifications (optional)", with: "Discard this synthetic edit"
        click_link "Draft history"
        within("dialog.wa-confirm-dialog[open]") { click_button "Discard changes" }
        assert_current_path owner_invitation_history_path, ignore_query: true
        assert_selector "[data-invitation-draft-id='#{saved.id}'] a[href='#{owner_invitation_composer_path(draft_id: saved.id)}']"
        assert_equal original_seed, saved.reload.selection_seed
        assert_equal original_revision, saved.lock_version
        visit owner_invitation_composer_path(draft_id: saved.id)
        assert_selector ".wa-inv-workspace__summary-notes", text: "Synthetic QA note; no client data."
        assert_selector ".wa-inv-workspace[aria-busy='false']"
        click_button "Edit task"
        fill_in "Clarifications (optional)", with: "Discard this synthetic edit"
        click_button "Cancel and reload saved task"
        assert_selector ".wa-inv-workspace__summary-notes", text: "Synthetic QA note; no client data."
        assert_selector ".wa-inv-workspace[aria-busy='false']"
        assert_no_selector "[data-wa-invitation-workspace-target='selectionEditNotice']", visible: true
        assert_equal original_seed, saved.reload.selection_seed
        assert_equal original_revision, saved.lock_version
        assert page.evaluate_script("window.dispatchEvent(new Event('beforeunload', {cancelable:true}))")

        page.execute_script("window.__taskCommitSignals = 0; window.addEventListener('wa:saved-task-committed', () => window.__taskCommitSignals++)")
        click_button "Edit task"
        fill_in "Clarifications (optional)", with: "Synthetic recovery after reload"
        assert_selector "[data-wa-invitation-workspace-target='recoveryStatus']", text: "Working changes saved for recovery", wait: 10
        assert_equal 0, page.evaluate_script("window.__taskCommitSignals")
        assert_selector "[data-wa-badge='owner_activity']", text: (initial_unread + 1).to_s, exact_text: true
        assert page.evaluate_script("window.dispatchEvent(new Event('beforeunload', {cancelable:true}))")
        assert_equal original_seed, saved.reload.selection_seed
        assert_equal original_revision, saved.lock_version
        assert_equal "Synthetic recovery after reload", saved.selection_checkpoint.reload.selection_payload.fetch("notes")
        # Full browser reload, not Turbo navigation (explicit discard still uses the branded modal).
        page.driver.browser.navigate.refresh
        assert_button "Restore editing"
        click_button "Restore editing"
        assert_field "Clarifications (optional)", with: "Synthetic recovery after reload"
        assert_selector "[data-wa-invitation-workspace-target='recoveryStatus']", text: "Working changes saved for recovery"
        click_button "Cancel and reload saved task"
        assert_selector ".wa-inv-workspace__summary-notes", text: "Synthetic QA note; no client data."
        assert_nil InvitationSelectionCheckpoint.find_by(invitation_draft_session_id: saved.id)

        click_button "Edit task"
        within("[data-operation-id='tests'] [data-action-facet='focus']") { choose "Unit tests" }
        fill_in "Clarifications (optional)", with: "Synthetic edited note"
        page.execute_script("window.__taskCommitSignals = 0; window.addEventListener('wa:saved-task-committed', () => window.__taskCommitSignals++)")
        click_button "Save changes"
        assert_selector ".wa-inv-workspace__summary-notes", text: "Synthetic edited note"
        assert_selector ".wa-inv-workspace[aria-busy='false']"
        assert_selector "[data-wa-badge='owner_activity']", text: (initial_unread + 2).to_s, exact_text: true
        assert_equal 1, page.evaluate_script("window.__taskCommitSignals")
        assert_equal 1, @workspace.invitation_draft_sessions.count
        assert_equal saved.id.to_s, URI.parse(page.current_url).query.then { |query| CGI.parse(query).fetch("draft_id").first }
        assert_operator saved.reload.lock_version, :>, original_revision
        assert page.evaluate_script("window.dispatchEvent(new Event('beforeunload', {cancelable:true}))")
        assert_text "Unit tests"
        visit owner_invitation_composer_path(draft_id: saved.id)
        assert_selector ".wa-inv-workspace__summary-notes", text: "Synthetic edited note"
        assert_selector ".wa-inv-workspace[aria-busy='false']"
        click_button "Edit task"
        assert_selector "[data-operation-id='tests'] [data-action-facet='focus'] input[value='unit']:checked"
        within("[data-operation-id='tests'] [data-action-facet='focus']") { choose "System tests" }
        fill_in "Clarifications (optional)", with: "Synthetic QA note; no client data."
        click_button "Save changes"
        assert_selector ".wa-inv-workspace__summary-notes", text: "Synthetic QA note; no client data."
        assert_selector ".wa-inv-workspace[aria-busy='false']"
        assert_equal original_seed, saved.reload.selection_seed
        assert_empty calls
        assert_equal 0, saved.ai_spend_entries.count

        # A second writer invalidates the open edit. Keep the local inputs,
        # disable retry, and use explicit cancel to reload the server revision.
        click_button "Edit task"
        saved.update!(title: "Concurrent synthetic title")
        conflict_revision = saved.reload.lock_version
        fill_in "Clarifications (optional)", with: "Unsaved conflict note"
        # The debounced write can detect the conflict before a manual submit.
        # Wait for the real server rejection rather than click a disabled button.
        assert_selector "[data-wa-invitation-workspace-target='recoveryStatus']", text: "The task or another tab changed.", wait: 10
        assert_selector ".wa-inv-workspace[aria-busy='false']"
        assert_field "Clarifications (optional)", with: "Unsaved conflict note"
        assert_button "Save changes", disabled: true
        refute page.evaluate_script("window.dispatchEvent(new Event('beforeunload', {cancelable:true}))")
        assert_equal original_seed, saved.reload.selection_seed
        assert_equal conflict_revision, saved.lock_version
        assert_nil InvitationSelectionCheckpoint.find_by(invitation_draft_session_id: saved.id)
        click_button "Cancel and reload saved task"
        assert_selector ".wa-inv-workspace__summary-notes", text: "Synthetic QA note; no client data."
        assert_selector ".wa-inv-workspace[aria-busy='false']"

        # Simulate only the checkpoint transport failing, without touching
        # canonical data or any provider. Input must remain on screen.
        click_button "Edit task"
        page.execute_script(<<~JS)
          window.__recoveryTestFetch = window.fetch
          window.fetch = (url, options) =>
            String(url).endsWith("/save_selection_checkpoint")
              ? Promise.reject(new Error("synthetic offline recovery"))
              : window.__recoveryTestFetch.call(window, url, options)
        JS
        begin
          fill_in "Clarifications (optional)", with: "Unacknowledged synthetic offline note"
          assert_selector "[data-wa-invitation-workspace-target='recoveryStatus']", text: "Recovery not confirmed.", wait: 10
          assert_field "Clarifications (optional)", with: "Unacknowledged synthetic offline note"
          assert_button "Save changes", disabled: true
          refute page.evaluate_script("window.dispatchEvent(new Event('beforeunload', {cancelable:true}))")
          assert_equal original_seed, saved.reload.selection_seed
          assert_equal conflict_revision, saved.lock_version
          assert_nil InvitationSelectionCheckpoint.find_by(invitation_draft_session_id: saved.id)
        ensure
          page.execute_script("window.fetch = window.__recoveryTestFetch; delete window.__recoveryTestFetch")
        end
        click_button "Cancel and reload saved task"
        assert_selector ".wa-inv-workspace__summary-notes", text: "Synthetic QA note; no client data."
        assert_selector ".wa-inv-workspace[aria-busy='false']"
        assert_empty calls
        assert_equal 0, saved.ai_spend_entries.count
        find("label[for=inv-workspace-budget]").click
        find(".rc-select-menu:not([hidden]) [role=option]", text: "$0.30", exact_text: true).click
        click_button "Authorize and continue"
        within("dialog.wa-confirm-dialog[open][data-wa-confirm-kind='paid']") do
          assert_text "$"
          click_button "Cancel"
        end
        assert_empty calls
        click_button "Authorize and continue"
        within("dialog.wa-confirm-dialog[open][data-wa-confirm-kind='paid']") { click_button "Authorize and continue" }
        assert_text "Which symptom?"
        assert_selector ".wa-inv-workspace[aria-busy='false']"
        assert_equal [InvitationDraft::Discovery::VERSION], calls
        assert_selector ".wa-inv-workspace__question", count: 1
        assert_selector "[role='progressbar'][aria-valuenow='0'][aria-valuemax='2']"
        click_button "I don't know — ask the client"
        assert_empty saved.reload.answers
        assert_equal [InvitationDraft::Discovery::VERSION], calls
        click_button "Next question"
        assert_text "Save or discard the current answer first."
        assert_selector ".wa-inv-workspace__question legend", text: "Which symptom?"
        click_button "Save answer"
        assert_selector ".wa-inv-workspace__question legend", text: "Which checks?"
        assert_selector ".wa-inv-workspace[aria-busy='false']"
        assert saved.reload.answers.fetch("Q-1").fetch("unknown")
        assert_selector "[role='progressbar'][aria-valuenow='1'][aria-valuemax='2']"
        assert_equal [InvitationDraft::Discovery::VERSION], calls
        click_button "Select all"
        assert_selector ".wa-inv-workspace__question input:checked", count: 2, visible: :all
        assert_not saved.reload.answers.key?("Q-2")
        click_button "Clear all"
        assert_no_selector ".wa-inv-workspace__question input:checked", visible: :all
        click_button "Select all"
        click_button "Save answer"
        assert_selector "[role='progressbar'][aria-valuenow='2'][aria-valuemax='2']"
        assert_selector ".wa-inv-workspace[aria-busy='false']"
        assert_equal ["Unit tests", "System tests"], saved.reload.answers.fetch("Q-2").fetch("selected")
        assert_equal [InvitationDraft::Discovery::VERSION], calls
        click_button "Previous question"
        assert_selector "button[aria-pressed='true']", text: "I don't know — ask the client"
        find(".wa-inv-workspace__question .wa-choice-toggle", text: "Validate").click
        assert saved.reload.answers.fetch("Q-1").fetch("unknown")
        click_button "Discard answer changes"
        assert_selector "button[aria-pressed='true']", text: "I don't know — ask the client"
        click_button "Generate documents"
        assert_selector "[data-wa-invitation-workspace-target='ownerDoc']", text: "Check Rails controller"
        find("label[for='inv-preview-client']").click
        assert_selector "[data-wa-invitation-workspace-target='clientDoc']", text: "Restore form"
        find("label[for='inv-preview-owner']").click
        assert_selector ".wa-inv-workspace[aria-busy='false']"
        assert_equal [InvitationDraft::Discovery::VERSION, InvitationDraft::Composition::VERSION], calls
        assert_current_path owner_invitation_composer_path, ignore_query: true
        draft = @workspace.invitation_draft_sessions.last
        assert draft.answers.fetch("Q-1").fetch("unknown")
        assert_equal "selection_v2", draft.selection_seed.fetch("version")
        assert_equal "Synthetic QA note; no client data.", draft.selection_seed.fetch("notes")
        items = draft.selection_seed.fetch("items").index_by { |item| item.fetch("source").fetch("domain") }
        assert_equal %w[repair tests], items.fetch("rails").fetch("operations")
        assert_equal({ "repair" => { "scope" => "single", "situation" => "existing", "focus" => "errors" },
          "tests" => { "scope" => "several", "focus" => "system" } }, items.fetch("rails").fetch("action_details"))
        refute items.fetch("react").key?("action_details")
        assert_equal %w[several single], items.fetch("rails").fetch("scopes")
        assert_equal "existing", items.fetch("rails").fetch("situation")
        assert_equal ["responsive"], items.fetch("react").fetch("operations")
        assert_equal ["project"], items.fetch("react").fetch("scopes")
        assert_equal "new", items.fetch("react").fetch("situation")
        assert_equal draft.selection_seed, inputs.first.fetch("structured_selection")
        assert_equal draft.selection_seed, inputs.second.fetch("structured_selection")
        assert_equal 1, draft.invitation_draft_revisions.count
        assert_selector "button[disabled]", text: "Send"
        assert_selector "a[href$='/revisions/1/client']", visible: :all
        assert_selector "a[href$='/revisions/1/owner']"

        # Reload the same saved draft; no provider calls or new charge.
        visit owner_invitation_composer_path(draft_id: draft.id)
        assert_selector "[data-wa-invitation-workspace-target='ownerDoc']", text: "Check Rails controller"
        find("label[for='inv-preview-client']").click
        assert_selector "[data-wa-invitation-workspace-target='clientDoc']", text: "Restore form"
        find("label[for='inv-preview-owner']").click
        assert_selector ".wa-inv-workspace[aria-busy='false']"
        assert_equal 2, calls.size
        assert_no_button "Edit task"
        within(".wa-inv-workspace__saved-action-details") do
          assert_selector ".wa-inv-workspace__saved-action", count: 2
          within(find("article", text: "Fix a bug")) do
            assert_text "One bounded task"
            assert_text "Existing system"
            assert_text "Runtime errors"
          end
          within(find("article", text: "Tests")) do
            assert_text "Several related tasks"
            assert_text "Not specified"
            assert_text "System tests"
          end
        end
        assert_selector "[data-wa-invitation-workspace-target='draftHistory'] summary", text: "Saved drafts"
        assert_button "New draft"
        assert_selector ".wa-inv-workspace__summary-grid > article", count: 2
        assert_selector ".wa-inv-workspace__summary-notes", text: "Synthetic QA note; no client data."
        assert_selector ".wa-inv-workspace__work-table tbody tr", count: 2
        assert_equal ["2", "3", "3"], all(".wa-inv-workspace__work-metrics .wa-inv-workspace__metric-value").map(&:text)
        assert_composer_icon_spacing
        check "R-1 · Restore form"
        fill_in "What should change?", with: "Add Turbo"
        click_button "Propose changes"
        assert_selector "[data-wa-invitation-workspace-target='candidateOwner']", text: "Check Rails controller and Turbo"
        assert_selector ".wa-inv-workspace[aria-busy='false']"
        assert_equal 1, draft.invitation_draft_revisions.count
        assert_equal 3, calls.size
        click_button "Apply changes"
        assert_selector "[data-wa-invitation-workspace-target='ownerDoc']", text: "Check Rails controller and Turbo"
        assert_selector ".wa-inv-workspace[aria-busy='false']"
        assert_equal 2, draft.invitation_draft_revisions.count
        assert_equal 3, calls.size
        assert_equal 3, draft.ai_spend_entries.count
        assert_equal 0, @workspace.client_request_invitations.count
        assert_current_path owner_invitation_composer_path, ignore_query: true
        [1440, 390, 320].each do |width|
          page.driver.browser.manage.window.resize_to(width, 900)
          bounds = page.evaluate_script("({page:document.documentElement.scrollWidth,viewport:innerWidth})")
          assert_operator bounds["page"], :<=, bounds["viewport"] + 1
        end
      end
    end
  ensure
    page.driver.browser.manage.window.resize_to(1440, 900)
  end

  test "question refresh never rebases a conflicting unsaved answer or spends" do
    draft = @workspace.invitation_draft_sessions.create!(
      creation_key: SecureRandom.hex(16), title: "Synthetic concurrent answer",
      goal: "Clarify a synthetic form symptom", locale: "en", state: "questions",
      discovery_round: 1, questions: [{ "id" => "Q-1", "text" => "Which symptom?",
        "options" => ["Save", "Validate"], "multiple" => false }])
    visit sign_in_path
    fill_in "Email address", with: @owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path

    OwnerIntelligence::Grok.stub(:enabled?, false) do
      visit owner_invitation_composer_path(draft_id: draft.id)
      assert_selector ".wa-inv-workspace[aria-busy='false']"
      within(".wa-inv-workspace__question") do
        find(".wa-choice-toggle", text: "Validate").click
        assert_selector "input[value='Validate']:checked", visible: :all
      end
      assert_empty draft.reload.answers

      # An independent committed answer changes the canonical revision.
      draft.save_answer!(question_id: "Q-1", revision: draft.lock_version,
        answer: { "selected" => ["Save"], "custom" => "", "unknown" => false })
      revision = draft.reload.lock_version
      click_button "Save answer"
      assert_text "Saved state changed. Your edits are preserved."
      assert_selector ".wa-inv-workspace[aria-busy='false']"
      assert_equal revision, draft.reload.lock_version
      click_button "Refresh saved state"
      assert_selector ".wa-inv-workspace[aria-busy='false']"
      within(".wa-inv-workspace__question") do
        assert_selector "input[value='Validate']:checked", visible: :all
        assert_text "Saved state changed. Your edits are preserved."
      end
      find("summary", text: "Review questions").click
      assert_selector ".wa-record-row__title .wa-choice-saved-note", text: "Save", exact_text: true
      click_button "Save answer"
      assert_selector ".wa-inv-workspace[aria-busy='false']"
      assert_equal revision, draft.reload.lock_version
      assert_equal ["Save"], draft.answers.fetch("Q-1").fetch("selected")

      click_button "Discard answer changes"
      within(".wa-inv-workspace__question") do
        assert_selector "input[value='Save']:checked", visible: :all
        find(".wa-choice-toggle", text: "Validate").click
      end
      click_button "Save answer"
      assert_selector ".wa-inv-workspace[aria-busy='false']"
      assert_equal ["Validate"], draft.reload.answers.fetch("Q-1").fetch("selected")
      assert_operator draft.lock_version, :>, revision
      assert_equal 0, draft.ai_spend_entries.count

      # Recover an exact committed answer after a lost response, without
      # resubmitting it or keeping a false unsaved state.
      within(".wa-inv-workspace__question") { find(".wa-choice-toggle", text: "Save", exact_text: true).click }
      draft.save_answer!(question_id: "Q-1", revision: draft.lock_version,
        answer: { "selected" => ["Save"], "custom" => "", "unknown" => false })
      revision = draft.reload.lock_version
      click_button "Refresh saved state"
      assert_selector ".wa-inv-workspace[aria-busy='false']"
      assert_selector ".wa-inv-workspace__question input[value='Save']:checked", visible: :all
      assert_no_button "Discard answer changes"
      assert_equal revision, draft.reload.lock_version
      assert_equal 0, draft.ai_spend_entries.count
    end
  end

  test "duplicate draft titles use persistent IDs in list and selected task" do
    first = @workspace.invitation_draft_sessions.create!(creation_key: "a" * 32,
      title: "Repair form", goal: "Synthetic first task", locale: "en")
    second = @workspace.invitation_draft_sessions.create!(creation_key: "b" * 32,
      title: "Repair form", goal: "Synthetic second task", locale: "en")
    visit sign_in_path
    fill_in "Email address", with: @owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path
    visit owner_invitation_composer_path
    assert_selector ".wa-inv-workspace[aria-busy='false']"
    find("summary", text: "Saved drafts").click
    [first, second].each do |draft|
      assert_selector "button[data-draft-id='#{draft.id}'] .wa-record-row__title", text: "##{draft.id} · Repair form", exact_text: true
      assert_selector "button[data-draft-id='#{draft.id}'] .wa-record-row__meta", text: "Created:"
    end
    assert_record_geometry("button[data-draft-id='#{first.id}']")
    find("button[data-draft-id='#{first.id}']").click
    assert_selector "[data-wa-invitation-workspace-target='savedTitle']", text: "##{first.id} · Repair form", exact_text: true
    assert_selector ".wa-inv-workspace[aria-busy='false']"
    find("summary", text: "Saved drafts").click
    find("button[data-draft-id='#{second.id}']").click
    assert_selector "[data-wa-invitation-workspace-target='savedTitle']", text: "##{second.id} · Repair form", exact_text: true
    assert_selector ".wa-inv-workspace[aria-busy='false']"
    assert_equal 2, @workspace.invitation_draft_sessions.count
    assert_equal ["Repair form", "Repair form"], [first.reload.title, second.reload.title]
    assert_equal 0, first.ai_spend_entries.count + second.ai_spend_entries.count
    visit owner_invitation_history_path
    assert_selector "h1", text: "Draft history"
    assert_link "Sent invitations"
    assert_selector "[data-invitation-draft-id='#{first.id}'] .wa-record-row__meta", text: "Updated:"
    assert_record_geometry("[data-invitation-draft-id='#{first.id}'] .wa-record-row")
  ensure
    page.driver.browser.manage.window.resize_to(1440, 900)
  end

  test "AI ledger keeps metadata in its row and footer separate" do
    @profile.ai_spend_entries.create!(
      operation: "synthetic_ledger_layout", model: "synthetic-model",
      request_digest: "f" * 64, status: "settled", reserved_ticks: 100,
      charged_ticks: 50, resolved_at: Time.current
    )
    visit sign_in_path
    fill_in "Email address", with: @owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path
    visit owner_ai_activity_path
    assert_selector ".wa-ai-ledger-record .wa-record-row__meta", text: "synthetic-model"
    assert_no_selector ".wa-ai-ledger-record .wa-record-section__actions"
    assert_selector ".wa-record-section__footer a", count: 3
    assert_no_selector "#owner-ai-activity .wa-banner__description"
    assert_record_geometry(".wa-ai-ledger-record .wa-record-row")
    footer_gap = page.evaluate_script(<<~JS)
      document.querySelector(".wa-record-section__footer").getBoundingClientRect().top -
        document.querySelector(".wa-ai-ledger-record").getBoundingClientRect().bottom
    JS
    assert_operator footer_gap, :>=, 16
  ensure
    page.driver.browser.manage.window.resize_to(1440, 900)
  end

  private

  def assert_record_geometry(selector)
    [1440, 390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 900)
      assert_selector selector
      result = page.evaluate_script(<<~JS, selector)
        (() => {
          const row = document.querySelector(arguments[0])
          const r = row.getBoundingClientRect()
          const icon = row.querySelector(".wa-record-row__icon").getBoundingClientRect()
          const title = row.querySelector(".wa-record-row__title").getBoundingClientRect()
          const meta = row.querySelector(".wa-record-row__meta").getBoundingClientRect()
          return { gap: title.left - icon.right, inside: meta.left >= r.left - 1 && meta.right <= r.right + 1 &&
            meta.top >= r.top - 1 && meta.bottom <= r.bottom + 1, right: meta.left >= title.right,
            page: document.documentElement.scrollWidth, viewport: innerWidth }
        })()
      JS
      assert_operator result["gap"], :>=, 8
      assert result["inside"], "Metadata outside record at #{width}px"
      assert result["right"], "Desktop metadata not to right" if width == 1440
      assert_operator result["page"], :<=, result["viewport"] + 1
    end
    page.driver.browser.manage.window.resize_to(1440, 900)
  end

  def assert_composer_icon_spacing
    gaps = page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll(".wa-inv-workspace .wa-inv-workspace__section-title"))
        .filter(node => node.getClientRects().length && node.querySelector(":scope > .rc-icon"))
        .map(node => parseFloat(getComputedStyle(node).columnGap) || 0)
    JS
    assert_operator gaps.length, :>=, 3
    assert gaps.all? { |gap| gap >= 6 }, "Composer icon gaps: #{gaps.inspect}"
  end
end
