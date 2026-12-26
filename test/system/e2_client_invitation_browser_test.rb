require "application_system_test_case"
require_relative "../support/owner_service_catalogue_test_data"
require "uri"

class E2ClientInvitationBrowserTest < ApplicationSystemTestCase
  include OwnerServiceCatalogueTestData

  setup do
    @previous_pilot = ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"]
    @previous_ai = ENV["RC_GROK_ENABLED"]
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
    ENV["RC_GROK_ENABLED"] = "false"
  end

  teardown do
    @previous_pilot.nil? ? ENV.delete("RC_LOCAL_CLIENT_REQUESTS_ENABLED") :
                           ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = @previous_pilot
    @previous_ai.nil? ? ENV.delete("RC_GROK_ENABLED") :
                        ENV["RC_GROK_ENABLED"] = @previous_ai
  end

  test "owner shares fragment-only invitation, guest sees sanitized preview and verified client gets draft" do
    owner = make_test_owner("e2-browser-own-#{SecureRandom.hex(4)}@example.test")
    workspace, _, _, capabilities = approved_profile_for(owner)
    offering = OwnerServices::Catalogue.new(workspace: workspace).create_draft!(
      service_fields(capabilities.first, title: "Synthetic Rails form correction")
    )
    version = offering.latest_version
    version.update!(approved_at: Time.current)
    offering.update!(approved_version: version, published_version: version)
    client = make_test_client("e2-browser-client-#{SecureRandom.hex(4)}@example.test")

    visit sign_in_path
    fill_in "Email address", with: owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path

    visit owner_invitations_path
    assert_text "Invite a client"
    fill_in "proposal_seed_title", with: "Fictional owner proposal"
    fill_in "proposal_seed_goal", with: "Private fictional source: should not be exposed in guest preview."
    find("input[name='service_version_ids[]']", match: :first).check
    click_button "Issue a 48-hour invitation"
    assert_selector ".wa-invite-issued:not([hidden])", wait: 10
    assert_selector "input[data-wa-invitation-issue-target='link']"
    invitation_url = find("input[data-wa-invitation-issue-target='link']").value
    assert_field "proposal_seed_title", with: "Fictional owner proposal"
    assert_field "proposal_seed_goal", with: "Private fictional source: should not be exposed in guest preview."
    assert_link "Preview invitation"
    assert_link "Download JSON"
    issued = workspace.client_request_invitations.order(:id).last
    assert_selector "#invitation-history-records [data-invitation-id='#{issued.id}']", visible: :all
    assert_selector "button[data-wa-invitation-issue-target='submit'][disabled]"
    assert_match(/#token=[0-9a-f]{64}\z/, invitation_url)
    refute_match(/\?invite_token=/, invitation_url)
    [1440, 390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 900)
      bounds = page.evaluate_script("({page:document.documentElement.scrollWidth,viewport:innerWidth})")
      assert_operator bounds["page"], :<=, bounds["viewport"] + 1
    end

    page.driver.browser.manage.window.resize_to(1440, 900)
    click_button "Sign out"
    visit invitation_url
    assert_current_path client_invitation_preview_path, wait: 10
    assert_text "Your project invitation"
    assert_text version.title
    assert_no_text "Private fictional source"
    refute_match(/token=/, page.current_url)
    [1440, 390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 900)
      bounds = page.evaluate_script("({page:document.documentElement.scrollWidth,viewport:innerWidth})")
      assert_operator bounds["page"], :<=, bounds["viewport"] + 1
    end

    page.driver.browser.manage.window.resize_to(1440, 900)
    visit sign_in_path
    fill_in "Email address", with: client.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path client_invitation_preview_path
    # The authenticated recipient must receive the same sanitized preview
    # before claiming; private owner seed material stays hidden until the
    # client deliberately claims the invitation and opens their own draft.
    assert_text "Your project invitation"
    assert_text version.title
    assert_no_text "Private fictional source"
    refute_match(/token=/, page.current_url)
    assert_no_selector "input[name='demo_consent']"
    click_button "Start my project request"
    # Capybara waits for the HTML response; reading the model immediately after
    # click can race the asynchronous Puma request and return nil.
    assert_text "Shape your project request", wait: 10
    intake = client.client_project_intakes.order(id: :desc).first
    assert intake
    assert_current_path edit_client_request_path(intake)
    assert_text "Private fictional source"
    assert_text "Let's define what needs to be built"
    assert_selector ".wa-scope__section", count: 12
    assert_text "What would you like to achieve?"
    assert_equal 0, intake.client_message_count
    [1440, 390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 900)
      bounds = page.evaluate_script("({page:document.documentElement.scrollWidth,viewport:innerWidth})")
      assert_operator bounds["page"], :<=, bounds["viewport"] + 1
    end
    # F2: explicitly save discovery, reload, then submit the same canonical
    # intake. The custom selects retain their native form values.
    page.driver.browser.manage.window.resize_to(1440, 900)
    note = "Synthetic client requirement: preserve the submitted form."
    fill_in "scope-business_goal", with: note
    %w[title project_type goal].each do |key|
      page.execute_script(<<~JS, key)
        const field = document.getElementById("fact_review_" + arguments[0]);
        field.value = "confirmed";
        field.dispatchEvent(new Event("change", { bubbles: true }));
      JS
    end
    click_button "Save changes"
    assert_text "Draft saved."
    assert_current_path edit_client_request_path(intake)
    assert_equal note, intake.reload.latest_scope_revision.answers.fetch("business_goal").fetch("text")
    visit edit_client_request_path(intake)
    assert_field "scope-business_goal", with: note
    assert_equal 0, intake.client_message_count
    click_button "Send request for review"
    assert_current_path client_request_path(intake), wait: 10
    assert_equal 1, intake.reload.client_message_count
    assert intake.client_request_invitation.reload.submitted_at
    assert_equal [version.id], intake.selected_service_offering_versions.pluck(:id)
    assert_equal 1, client.client_project_intakes.count
    assert_equal 0, AiSpendEntry.count

    # The owner sees the submitted request, not merely the pre-claim proposal.
    click_button "Sign out"
    visit sign_in_path
    fill_in "Email address", with: owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path
    visit admin_project_intakes_path(view: "incoming")
    assert_selector ".wa-requests__record--unread", text: intake.title
    within(".wa-requests__record--unread", text: intake.title) do
      find("summary").click
      find("a[href='#{project_intake_path(intake)}']").click
    end
    assert_current_path project_intake_path(intake)
    assert_equal 0, AiSpendEntry.count
    visit admin_project_intakes_path(view: "incoming")
    assert_no_selector ".wa-requests__record--unread", text: intake.title
  ensure
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  test "owner notification feed refreshes in place and respects workspace and read state" do
    owner = make_test_owner("owner-feed-#{SecureRandom.hex(4)}@example.test")
    workspace, = approved_profile_for(owner)
    other_owner = make_test_owner("foreign-feed-#{SecureRandom.hex(4)}@example.test")
    other_workspace, = approved_profile_for(other_owner)

    visit sign_in_path
    fill_in "Email address", with: owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path, wait: 10
    visit owner_notifications_path(filter: "unread")
    assert_selector "[data-wa-live-notifications='unread']"
    page.execute_script("document.body.dataset.ownerFeedAcceptance = 'same-document'")
    attributes = {
      seed_project_type: "rails_bugfix", seed_goal: "Private synthetic owner hypothesis",
      service_version_ids: [], expires_at: 48.hours.from_now
    }
    invite = workspace.client_request_invitations.create!(attributes.merge(
      seed_title: "Synthetic live owner notification",
      token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32))
    ))
    foreign = other_workspace.client_request_invitations.create!(attributes.merge(
      seed_title: "Foreign synthetic owner notification",
      token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32))
    ))
    event = workspace.activity_events.find_by!(subject_type: "ClientRequestInvitation",
      subject_id: invite.id, kind: "invitation_issued")
    other_event = other_workspace.activity_events.find_by!(subject_type: "ClientRequestInvitation",
      subject_id: foreign.id, kind: "invitation_issued")
    selector = "[data-owner-notification-id='#{event.id}']"
    page.execute_script("window.dispatchEvent(new Event('focus'))")
    assert_selector "#{selector}.wa-notifications__unread", wait: 25
    assert_no_selector "[data-owner-notification-id='#{other_event.id}']"
    refute ActivityEventRead.exists?(owner_user_id: owner.id, activity_event_id: event.id)
    assert_selector "body[data-owner-feed-acceptance='same-document']"
    Activity::Inbox.mark_read!(owner: owner, event: event)
    page.execute_script("window.dispatchEvent(new Event('focus'))")
    assert_no_selector selector, wait: 25
    assert_selector "body[data-owner-feed-acceptance='same-document']"
    assert_current_path owner_notifications_path, ignore_query: true
    click_link I18n.t("notifications.all")
    assert_selector "#{selector}:not(.wa-notifications__unread)"
    assert_no_selector "[data-owner-notification-id='#{other_event.id}']"
  end

  test "owner request lists refresh while retaining selected tab and open record" do
    owner = make_test_owner("owner-lists-#{SecureRandom.hex(4)}@example.test")
    workspace, = approved_profile_for(owner)
    other_owner = make_test_owner("foreign-lists-#{SecureRandom.hex(4)}@example.test")
    other_workspace, = approved_profile_for(other_owner)
    client = make_test_client("owner-lists-client-#{SecureRandom.hex(4)}@example.test")
    attributes = {
      seed_project_type: "rails_bugfix", seed_goal: "Synthetic owner list hypothesis",
      service_version_ids: [], expires_at: 48.hours.from_now
    }
    issue = ->(target, title) do
      target.client_request_invitations.create!(attributes.merge(
        seed_title: title, token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32))
      ))
    end
    initial = issue.call(workspace, "Initial synthetic outgoing record")

    visit sign_in_path
    fill_in "Email address", with: owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path, wait: 10
    visit admin_project_intakes_path(view: "outgoing")
    assert_selector "#wa-requests-tab-outgoing[aria-selected='true']"
    assert_selector "[data-wa-live-requests='owner']"
    page.execute_script("document.body.dataset.ownerRequestsAcceptance = 'same-document'")
    initial_selector = "[data-owner-invitation-id='#{initial.id}']"
    find("#{initial_selector} > summary").click
    assert_selector "#{initial_selector}[open]"
    invite = issue.call(workspace, "New synthetic outgoing record")
    foreign = issue.call(other_workspace, "Foreign synthetic outgoing record")
    page.execute_script("document.activeElement.blur(); window.dispatchEvent(new Event('focus'))")
    assert_selector "#{initial_selector}[open]"
    find("#{initial_selector} > summary").click
    page.execute_script("document.activeElement.blur(); window.dispatchEvent(new Event('focus'))")
    assert_selector "[data-owner-invitation-id='#{invite.id}']", wait: 25
    assert_no_selector "[data-owner-invitation-id='#{foreign.id}']", visible: :all
    assert_selector "#wa-requests-tab-outgoing[aria-selected='true']"
    assert_selector "#wa-requests-incoming[hidden]", visible: :all
    intake = client.client_project_intakes.create!(
      workspace: workspace, title: "Synthetic incoming request", project_type: "rails_bugfix",
      goal: "Synthetic client request with a bounded scope.", demo_consent_at: Time.current, status: "interviewing"
    )
    intake.intake_messages.create!(role: "client", body: "Synthetic incoming client message")
    page.execute_script("window.dispatchEvent(new Event('focus'))")
    assert_selector "[data-owner-request-id='#{intake.id}'].wa-requests__record--unread", visible: :all, wait: 25
    assert_selector "#wa-requests-tab-outgoing[aria-selected='true']"
    assert_selector "body[data-owner-requests-acceptance='same-document']"
    assert_current_path admin_project_intakes_path(view: "outgoing")
  end

  test "recipient reads structured approved document and exact source on narrow screens" do
    owner = make_test_owner("document-owner-#{SecureRandom.hex(4)}@example.test")
    workspace, = approved_profile_for(owner)
    client = make_test_client("document-client-#{SecureRandom.hex(4)}@example.test")
    draft = workspace.invitation_draft_sessions.create!(
      creation_key: SecureRandom.hex(16), title: "Synthetic client document", goal: "Private owner goal not for recipient", locale: "en", state: "ready")
    context = InvitationDraft::Context.new(owner: owner, workspace: workspace, allow_private_classifications: true)
    row = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version, context: context,
      payload: { "title" => draft.title, "blocks" => [{ "id" => "R-1", "section" => "scope",
        "status" => "proposed", "human" => "Repair a fictional form.", "technical" => "Review Rails validation.", "evidence_ids" => [] }] })
    review = InvitationDraft::DeliveryReview.prepare(owner: owner, draft: draft, recipient_email: client.email, project_type: "rails_bugfix")
    invite = InvitationDraft::DeliveryReview.deliver!(owner: owner, draft: draft, review_token: review.fetch(:review_token), share_approved: true)
    visit sign_in_path
    fill_in "Email address", with: client.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path client_home_path, wait: 10
    page.driver.browser.manage.window.resize_to(1440, 900)
    visit addressed_client_invitations_path
    assert_current_path addressed_client_invitations_path
    assert_nil invite.reload.recipient_read_at
    selector = "[data-client-invitation-id='#{invite.id}'] button.wa-record-row"
    assert_selector "#{selector} .wa-unread-count", text: "1"
    [1440, 390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 900)
      bounds = page.evaluate_script("({page:document.documentElement.scrollWidth,viewport:innerWidth})")
      assert_operator bounds["page"], :<=, bounds["viewport"] + 1
    end
    find(selector).click
    assert_current_path addressed_client_invitation_path(invite)
    assert_selector ".wa-client-document .wa-inv-workspace__requirement", count: 1
    assert_text "Repair a fictional form."
    assert_no_text draft.goal
    assert_no_text row.owner_digest
    within(".wa-client-document") do
      assert_selector ".wa-inv-workspace__secondary:not([open])"
      assert_no_text "Review Rails validation."
      find(".wa-inv-workspace__secondary > summary").click
      assert_text "Review Rails validation."
      assert_selector ".ws-owner-skill-chip", text: "Rails"
      find(".wa-inv-workspace__secondary > summary").click
      assert_selector ".wa-inv-workspace__secondary:not([open])"
      assert_no_text "Review Rails validation."
      assert_selector ".wa-inv-workspace__document-source:not([open])"
      find(".wa-inv-workspace__document-source > summary").click
      assert_selector ".wa-inv-workspace__document-source[open] .wa-inv-workspace__paper", text: row.package_digest
      assert_selector ".wa-inv-workspace__paper-section", count: 1
      assert_selector ".wa-inv-workspace__paper h6", text: "Customer outcome"
      assert_no_selector ".wa-inv-workspace__document-source[open] pre"
      assert_button "Download", disabled: false
    end
    assert_equal row.document_for("client"), page.evaluate_script("document.querySelector('.wa-client-document [data-approved-client-document]').textContent")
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
      within(".wa-client-document .wa-inv-workspace__paper") { click_button "PDF" }
      printed = page.evaluate_script("window.waPrinted")
      assert_equal 1, printed.fetch("sections")
      assert_equal 0, printed.fetch("controls")
      assert_equal true, printed.fetch("active")
      assert_includes printed.fetch("text"), row.package_digest
      assert_no_selector ".wa-document-print-sheet", visible: :all
      assert_no_selector "body.wa-document-printing", visible: :all
    ensure
      page.execute_script("window.print = window.waOriginalPrint; delete window.waPrinted;")
    end
    # Capture the actual Blob and filename at the browser download boundary;
    # never write a test file to the CI runner's download directory.
    page.execute_script(<<~JS)
      window.waTestDownload = {};
      window.waOriginalCreateObjectURL = URL.createObjectURL;
      window.waOriginalAnchorClick = HTMLAnchorElement.prototype.click;
      URL.createObjectURL = function(blob) {
        window.waTestDownload.body = blob.text();
        return window.waOriginalCreateObjectURL.call(URL, blob);
      };
      HTMLAnchorElement.prototype.click = function() {
        if (this.href.startsWith("blob:") && this.download) {
          window.waTestDownload.filename = this.download;
          return;
        }
        return window.waOriginalAnchorClick.call(this);
      };
    JS
    begin
      within(".wa-client-document .wa-inv-workspace__paper") { click_button "Download" }
      captured = page.driver.browser.execute_async_script(<<~JS)
        const done = arguments[arguments.length - 1];
        const result = window.waTestDownload;
        if (!result.body) { done(null); return; }
        result.body.then(body => done({ body, filename: result.filename }));
      JS
      assert_equal({ "body" => row.document_for("client"), "filename" => "invitation-v#{row.number}-client.md" }, captured)
    ensure
      page.execute_script("URL.createObjectURL = window.waOriginalCreateObjectURL; HTMLAnchorElement.prototype.click = window.waOriginalAnchorClick; delete window.waTestDownload;")
    end
    [1440, 390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 900)
      bounds = page.evaluate_script("({page:document.documentElement.scrollWidth,viewport:innerWidth})")
      assert_operator bounds["page"], :<=, bounds["viewport"] + 1
    end
    assert invite.reload.recipient_read_at
    assert_nil invite.project_intake_id
    assert_equal 0, draft.ai_spend_entries.count
  ensure
    page.driver.browser.manage.window.resize_to(1440, 900)
  end

  test "bound recipient saves contextual choices and submits the same reviewed revision" do
    owner = make_test_owner("ctx-browser-owner-#{SecureRandom.hex(4)}@example.test")
    workspace, = approved_profile_for(owner)
    client = make_test_client("ctx-browser-client-#{SecureRandom.hex(4)}@example.test")
    draft = workspace.invitation_draft_sessions.create!(
      creation_key: SecureRandom.hex(16), title: "Fictional booking repair",
      goal: "Private owner hypothesis", locale: "en", state: "ready")
    context = InvitationDraft::Context.new(owner: owner, workspace: workspace, allow_private_classifications: true)
    row = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version, context: context,
      payload: { "title" => draft.title, "blocks" => [
        { "id" => "R-1", "section" => "functions", "status" => "proposed",
          "human" => "One booking per slot.", "technical" => "Inspect concurrency.", "evidence_ids" => [] },
        { "id" => "R-2", "section" => "dependencies", "status" => "unknown",
          "human" => "Staging access is not yet known.", "technical" => "Check permissions.", "evidence_ids" => [] },
        { "id" => "R-3", "section" => "acceptance", "status" => "unknown",
          "human" => "Which booking scenarios should acceptance cover?", "technical" => "Review test evidence.",
          "evidence_ids" => [], "decision_kind" => "booking_acceptance_v1" }
      ] })
    invitation = InvitationDraft::AddressedDelivery.call(owner: owner, draft: draft,
      recipient_id: client.id, revision: draft.reload.lock_version, document_number: row.number,
      package_digest: row.package_digest, client_digest: row.client_digest,
      project_type: "rails_bugfix", delivery_key: SecureRandom.hex(16), share_approved: true)
    intake = OwnerInvitations::Claim.call(invitation: invitation, client: client)
    visit sign_in_path
    fill_in "Email address", with: client.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path client_home_path, wait: 10
    visit edit_client_request_path(intake)
    assert_selector "[data-contextual-progress] strong", text: "0 / 3"
    assert_selector "[data-contextual-progress-track][aria-valuenow='0'][aria-valuemax='3']"
    assert_selector "[data-contextual-progress-track] .ws-owner-progress-segment", count: 3
    assert_no_selector "[data-contextual-progress-track] .is-complete"
    assert_selector ".wa-contextual-navigation", text: "Question 1 / 3"
    assert_selector "#contextual-decisions .wa-card-steps .wa-card-step[data-card-state=pending]", count: 3
    assert_selector "#contextual-decisions .wa-card-steps .wa-card-step[aria-current=step]", count: 1
    assert_selector "#option_id_custom", visible: :all
    assert_selector "label.wa-choice-special:has(#option_id_custom) i.bi-pencil-square"
    assert_selector "label.wa-choice-toggle:has(#option_id_retain) .wa-choice-toggle__track"
    assert_no_selector "#contextual-decision-form [data-wa-choice-assessment]", visible: :all
    assert_no_selector "#contextual-decision-form [data-wa-choice-group-target='bulk']", visible: :all
    assert_selector ".wa-contextual-navigation button[aria-label='Previous question'][disabled]"
    assert_no_selector "textarea[name='project_intake[goal]']"
    assert_no_selector "#contextual-decision-form input[type=radio]:checked"
    assert_no_selector "form[action='#{submit_client_request_path(intake)}']"
    assert_no_text draft.goal
    find("label.wa-choice-toggle:has(#option_id_retain)").click
    fill_in "note", with: "Unsaved fictional note"
    find("[data-contextual-navigation='next_question']").click
    assert_selector "dialog.wa-confirm-dialog[open][data-wa-confirm-kind='discard']"
    within("dialog.wa-confirm-dialog") { click_button "Keep editing" }
    assert_checked_field "option_id_retain", visible: :all
    assert_field "note", with: "Unsaved fictional note"

    # Exercise actual Stimulus disconnect/reconnect while the native form is dirty.
    # A new controller must not mistake the edited DOM values for committed defaults.
    assert page.evaluate_async_script(<<~JS), "contextual guard should reconnect with an unsaved draft"
      const done = arguments[arguments.length - 1]
      const section = document.querySelector("#contextual-decisions")
      const stimulus = window.Stimulus
      const identifier = "wa-contextual-navigation"
      if (!section || !stimulus?.getControllerForElementAndIdentifier(section, identifier)) { done(false); return }
      const controllers = section.getAttribute("data-controller")
      const deadline = performance.now() + 3000
      const waitFor = (connected, callback) => {
        const current = Boolean(stimulus.getControllerForElementAndIdentifier(section, identifier))
        if (current === connected) { callback(); return }
        if (performance.now() >= deadline) { section.setAttribute("data-controller", controllers); done(false); return }
        setTimeout(() => waitFor(connected, callback), 10)
      }
      section.removeAttribute("data-controller")
      waitFor(false, () => {
        section.setAttribute("data-controller", controllers)
        waitFor(true, () => done(true))
      })
    JS
    assert_checked_field "option_id_retain", visible: :all
    assert_field "note", with: "Unsaved fictional note"
    assert_equal 0, intake.intake_answers.count
    find("[data-contextual-navigation='next_question']").click
    assert_selector "dialog.wa-confirm-dialog[open][data-wa-confirm-kind='discard']", count: 1
    within("dialog.wa-confirm-dialog[open]") { click_button "Discard changes" }
    assert_selector "#contextual-decision-form legend", text: "Staging access"
    assert_selector "[data-contextual-progress-track][aria-valuenow='0']"
    assert_equal 0, intake.intake_answers.count
    find("[data-contextual-navigation='review']").click
    assert_no_selector "#contextual-decision-form"
    assert_selector "details.wa-contextual-decisions-list[open]"
    assert_no_selector "form[action='#{submit_client_request_path(intake)}']"
    assert_equal 0, intake.intake_answers.count
    click_link I18n.t("contextual_intake.resume")
    assert_selector "#contextual-decision-form legend", text: "One booking per slot."
    assert_no_selector "#contextual-decision-form input[type=radio]:checked"
    assert_field "note", with: ""
    [1440, 390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 900)
      bounds = page.evaluate_script("({page:document.documentElement.scrollWidth,viewport:innerWidth})")
      assert_operator bounds["page"], :<=, bounds["viewport"] + 1
    end
    assert_no_selector "#contextual-decisions .wa-client-form__section-head .rc-hint"
    assert_no_selector ".wa-client-document .wa-inv-workspace__requirement > .wa-inv-workspace__document-field:nth-child(2) > strong"
    within(".wa-client-document") do
      assert_selector ".wa-inv-workspace__requirement", count: 1
      assert_selector ".wa-inv-workspace__reader-position", text: "1 / 3"
      assert_selector ".wa-card-steps button[data-card-state=source]", count: 3
      assert_selector ".wa-card-steps button[aria-current=step]", count: 1
      2.times { find("button[aria-label='Next section']").click }
      assert_selector ".wa-inv-workspace__reader-position", text: "3 / 3"
      assert_selector ".wa-inv-workspace__document-field > strong", text: "Decision options", exact_text: true
    end
    assert_no_text I18n.t("e2.owner_seed_warning")
    assert_selector ".wa-contextual-note > i.bi-chat-left-text"
    assert_selector "#note[rows='1'][maxlength='200'][data-wa-autogrow-smooth-value='true']"
    geometry = page.evaluate_script(<<~JS)
      (() => {
        const note = document.querySelector("#note"), choice = document.querySelector(".wa-contextual-choice");
        const probe = document.createElement("span");
        probe.style.backgroundColor = "var(--ws-soft)";
        choice.append(probe);
        const soft = getComputedStyle(probe).backgroundColor;
        probe.remove();
        return { height: parseFloat(note.style.height),
                 min: parseFloat(getComputedStyle(note).minHeight),
                 color: getComputedStyle(choice).backgroundColor, soft,
                 panel: getComputedStyle(document.querySelector("#contextual-decisions")).backgroundColor };
      })()
    JS
    assert_operator geometry["height"], :<=, 52
    assert_operator geometry["height"], :>=, geometry["min"]
    assert_equal geometry["soft"], geometry["color"]
    refute_equal geometry["panel"], geometry["color"]
    find("#note").set("Fictional validation test.\nCheck malformed data.\nConfirm saved record.\nVerify error handling.")
    expanded = page.evaluate_script("parseFloat(document.querySelector('#note').style.height)")
    assert_operator expanded, :>, geometry["height"]
    find("#note").set("Short note")
    reduced = page.evaluate_script("parseFloat(document.querySelector('#note').style.height)")
    assert_operator reduced, :<, expanded
    find("label.wa-choice-toggle:has(#option_id_retain)").click
    assert_selector ".wa-contextual-choice:has(input:checked)"
    fill_in "note", with: "Duplicates with concurrent requests"
    click_button I18n.t("e2.save_draft")
    assert_selector "[data-contextual-progress] strong", text: "1 / 3", wait: 10
    assert_selector "[data-contextual-progress-track][aria-valuenow='1'] .is-complete", count: 1
    assert_selector "#contextual-decisions .wa-card-steps .wa-card-step[data-card-state=saved]", count: 1
    colors = page.evaluate_script(<<~JS)
      (() => {
        const track = document.querySelector("[data-contextual-progress-track]")
        const probe = document.createElement("span")
        probe.style.backgroundColor = "var(--ws-teal)"
        track.append(probe)
        const result = {
          saved: getComputedStyle(track.querySelector(".is-complete")).backgroundColor,
          pending: getComputedStyle(track.querySelector(".ws-owner-progress-segment:not(.is-complete)")).backgroundColor,
          teal: getComputedStyle(probe).backgroundColor
        }
        probe.remove()
        return result
      })()
    JS
    assert_equal colors["teal"], colors["saved"]
    refute_equal colors["pending"], colors["saved"]
    refute_equal "rgba(0, 0, 0, 0)", colors["saved"]
    assert_selector "#contextual-decision-form legend", text: "Staging access"
    assert_contextual_previous_saved_answer
    assert_field "note", with: "Duplicates with concurrent requests"
    assert_selector "[data-contextual-progress-track][aria-valuenow='1']"
    find("[data-contextual-navigation='next_question']").click
    assert_selector "#contextual-decision-form legend", text: "Staging access"
    assert_equal 1, intake.intake_answers.count
    find("label.wa-choice-special:has(#option_id_delegate)").click
    click_button I18n.t("e2.save_draft")
    assert_selector "[data-contextual-progress] strong", text: "2 / 3", wait: 10
    assert_selector "#contextual-decision-form legend", text: "Which booking scenarios"
    assert_no_selector "#contextual-decision-form input[type=checkbox]:checked"
    within("#contextual-decision-form") do
      assert_selector ".wa-choice-toggle", count: 4
      assert_selector ".wa-choice-special-rail [data-wa-choice-group-target='bulk'][aria-pressed='false']"
      find("label.wa-choice-toggle:has(#option_ids_valid_booking)").click
      assert_checked_field "option_ids_valid_booking", visible: :all
      assert_selector "[data-wa-choice-group-target='bulk'][aria-pressed='mixed']"
      find("label.wa-choice-special:has(#option_ids_unknown)").click
      assert_unchecked_field "option_ids_valid_booking", visible: :all
      assert_checked_field "option_ids_unknown", visible: :all
      find("[data-wa-choice-group-target='bulk']").click
      assert_selector "[data-wa-choice-group-target='bulk'][aria-pressed='true']"
      assert_unchecked_field "option_ids_unknown", visible: :all
      assert_selector "input[data-wa-choice-kind='concrete']:checked", count: 4, visible: :all
      find("[data-wa-choice-group-target='bulk']").click
      assert_selector "[data-wa-choice-group-target='bulk'][aria-pressed='false']"
      assert_no_selector "input[data-wa-choice-kind='concrete']:checked", visible: :all
      find("label.wa-choice-special:has(#option_ids_delegate)").click
      find("label.wa-choice-toggle:has(#option_ids_valid_booking)").click
      assert_unchecked_field "option_ids_delegate", visible: :all
      assert_equal 2, intake.intake_answers.count
      assert_nil invitation.reload.submitted_at
      # Deliberately bypass the native change event to exercise server rejection
      # of a forged mixed sentinel/concrete submission, not normal UI behavior.
      page.execute_script("document.querySelector('#option_ids_unknown').checked = true")
      values = page.evaluate_script("new FormData(document.querySelector('#contextual-decision-form')).getAll('option_ids[]')")
      assert_equal %w[unknown valid_booking], values.sort
      click_button I18n.t("e2.save_draft")
    end
    assert_selector "#contextual-decisions [role=alert]", text: I18n.t("contextual_intake.invalid"), wait: 10
    assert_selector "[data-contextual-progress] strong", text: "2 / 3"
    assert_equal 2, intake.intake_answers.count
    assert_checked_field "option_ids_valid_booking", visible: :all
    assert_checked_field "option_ids_unknown", visible: :all
    find("label.wa-choice-special:has(#option_ids_unknown)").click
    find("label.wa-choice-toggle:has(#option_ids_concurrent_booking)").click
    assert_unchecked_field "option_ids_unknown", visible: :all
    click_button I18n.t("e2.save_draft")
    assert_selector "[data-contextual-progress] strong", text: "3 / 3", wait: 10
    assert_text "Duplicates with concurrent requests"
    assert_text I18n.t("contextual_intake.options.delegate")
    assert_nil invitation.reload.submitted_at
    refute ProjectIntake.submitted_for_owner.exists?(id: intake.id)
    visit edit_client_request_path(intake)
    assert_selector "[data-contextual-progress] strong", text: "3 / 3"
    assert_selector "details.wa-contextual-decisions-list[open]"
    [1440, 390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 900)
      geometry = page.evaluate_script(<<~JS)
        (() => {
          const summary = document.querySelector(".wa-contextual-decisions-list > summary");
          const icon = summary.querySelector(".wa-record-row__icon").getBoundingClientRect();
          const label = summary.querySelector(".wa-contextual-decisions-list__title").getBoundingClientRect();
          const arrow = summary.querySelector(".wa-contextual-decisions-list__chevron").getBoundingClientRect();
          const box = summary.getBoundingClientRect();
          return {gap: label.left - icon.right, arrowGap: arrow.left - label.right,
                  arrowInside: arrow.right <= box.right, height: box.height,
                  page: document.documentElement.scrollWidth, viewport: innerWidth};
        })()
      JS
      assert_operator geometry["gap"], :>=, 8
      assert_operator geometry["arrowGap"], :>=, 8
      assert geometry["arrowInside"]
      assert_operator geometry["height"], :>=, 44
      assert_operator geometry["page"], :<=, geometry["viewport"] + 1
    end
    find("details.wa-contextual-decisions-list > summary").click
    assert_selector "details.wa-contextual-decisions-list:not([open])", wait: 5
    assert_no_text "Duplicates with concurrent requests"
    find("details.wa-contextual-decisions-list > summary").click
    assert_selector "details.wa-contextual-decisions-list[open]", wait: 5
    assert_text "Duplicates with concurrent requests"
    assert_no_text I18n.t("contextual_intake.submit_hint")
    find("details.wa-contextual-submit__info > summary").click
    assert_text I18n.t("contextual_intake.submit_hint")
    find("details.wa-contextual-submit__info > summary").click
    assert_selector "details.wa-contextual-submit__info:not([open])", wait: 5
    assert_nil invitation.reload.submitted_at
    click_button I18n.t("e2.submit_action")
    assert_current_path client_request_path(intake), wait: 10
    assert_selector "[data-submitted-contextual-decisions]", text: "Duplicates with concurrent requests"
    assert_text I18n.t("contextual_intake.options.delegate")
    assert invitation.reload.submitted_at
    assert_equal 3, intake.intake_answers.count
    assert_text I18n.t("contextual_intake.options.concurrent_booking")
    assert_equal 0, AiSpendEntry.count
    assert_selector "header[data-wa-banner=standard] .wa-banner__path", text: [I18n.t("client_requests.eyebrow"), intake.title].join(" / ").upcase, exact_text: true
    assert_selector ".wa-detail-shell__main #client-request-description[data-submitted-contextual-decisions]"
    assert_no_text I18n.t("contextual_intake.submit_hint")
    assert_no_text I18n.t("e2.owner_seed_warning")
    assert_no_text I18n.t("client_requests.demo_warning")
    [1440, 390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 900)
      # Measure initial alignment at the page origin, not while the rail is stuck.
      page.execute_script("window.scrollTo({ top: 0, left: 0, behavior: 'instant' })")
      geometry = page.evaluate_async_script(<<~JS)
        const done = arguments[arguments.length - 1];
        requestAnimationFrame(() => requestAnimationFrame(() => {
          const rail = document.querySelector(".wa-detail-shell__aside");
          const main = document.querySelector(".wa-detail-shell__main");
          const summary = document.querySelector(".wa-client-request__proposal > summary");
          const icon = summary.querySelector(".wa-record-row__icon").getBoundingClientRect();
          const title = summary.querySelector(".wa-client-request__proposal-title").getBoundingClientRect();
          const arrow = summary.querySelector(".wa-client-request__proposal-chevron").getBoundingClientRect();
          done({ page: document.documentElement.scrollWidth, viewport: innerWidth,
                   gap: title.left - icon.right, arrowGap: arrow.left - title.right,
                   railTop: rail.getBoundingClientRect().top, mainTop: main.getBoundingClientRect().top,
                   stickyTop: parseFloat(getComputedStyle(rail).top),
                   headerHeight: document.querySelector(".app-header").getBoundingClientRect().height,
                   scrollY: window.scrollY, position: getComputedStyle(rail).position,
                   railLeft: rail.getBoundingClientRect().left, mainLeft: main.getBoundingClientRect().left });
        }));
      JS
      assert_operator geometry["page"], :<=, geometry["viewport"] + 1
      assert_operator geometry["gap"], :>=, 8
      assert_operator geometry["arrowGap"], :>=, 8
      if width == 1440
        assert_in_delta 0, geometry["scrollY"], 1, "measure initial alignment at the page origin"
        assert_equal "sticky", geometry["position"]
        assert_operator geometry["railLeft"], :<, geometry["mainLeft"]
        assert_in_delta geometry["mainTop"], geometry["railTop"], 2
        assert_in_delta geometry["headerHeight"] + 16, geometry["stickyTop"], 2
      else
        assert_equal "static", geometry["position"]
      end
    end
    find(".wa-client-request__proposal > summary").click
    assert_selector ".wa-client-request__proposal[open]"
    assert_selector ".wa-client-request__proposal .wa-client-document"
    assert_selector ".wa-client-request__proposal [data-approved-client-document]", visible: :all
    find(".wa-client-request__proposal > summary").click
    assert_selector ".wa-client-request__proposal:not([open])", wait: 5

    using_session(:contextual_owner_review) do
      visit sign_in_path
      fill_in "Email address", with: owner.email
      fill_in "Password", with: PASSWORD
      click_button "Sign in"
      assert_current_path workspace_path, wait: 10
      visit project_intake_path(intake)
      find("a[data-owner-contextual-entry]").click
      assert_current_path project_intake_path(intake)
      assert_selector "dialog.wa-page-dialog[open]"
      within_frame(find("iframe[data-wa-embedded-page]")) do
        assert_selector "#owner-contextual-requirements"
        assert_no_selector "#contextual-owner-review-form"
        click_button I18n.t("contextual_intake.save_requirements")
        assert_selector "[data-owner-review-set-version='1']", wait: 10
        find("a[data-owner-review-row='R-1']").click
        assert_selector "[data-owner-review-client-source]", text: "Duplicates with concurrent requests"
        assert_no_selector "#contextual-owner-review-form input[type=radio]:checked", visible: :all
        within("#contextual-owner-review-form") do
          assert_selector "label.wa-choice-toggle:has(#owner_review_needs_clarification) .wa-choice-toggle__track"
          assert_selector "label.wa-choice-special:has(#owner_review_custom) i.bi-pencil-square"
          assert_no_selector "[data-wa-choice-group-target='bulk'], [data-wa-choice-assessment]", visible: :all
          find("label.wa-choice-special:has(#owner_review_custom)").click
          assert_checked_field "owner_review_custom", visible: :all
          find("label.wa-choice-toggle:has(#owner_review_needs_clarification)").click
          assert_unchecked_field "owner_review_custom", visible: :all
          assert_checked_field "owner_review_needs_clarification", visible: :all
          assert_selector "input[type=radio][name='review[disposition]']:checked", count: 1, visible: :all
          fill_in "owner_review_note", with: "Inspect concurrent requests"
        end
        assert_equal 1, intake.intake_requirement_sets.count
      end
      assert_selector "iframe[data-wa-dirty='true']"
      find("dialog.wa-page-dialog button[data-action='wa-page-dialog#close']").click
      assert_selector "dialog.wa-confirm-dialog[open]"
      find("dialog.wa-confirm-dialog [data-action='wa-page-dialog#cancelDiscard']").click
      assert_no_selector "dialog.wa-confirm-dialog[open]"
      [1440, 390, 320].each do |width|
        page.driver.browser.manage.window.resize_to(width, 900)
        within_frame(find("iframe[data-wa-embedded-page]")) do
          assert_field "owner_review_note", with: "Inspect concurrent requests"
          assert_checked_field "owner_review_needs_clarification", visible: :all
          bounds = page.evaluate_script("({page:document.documentElement.scrollWidth,viewport:innerWidth})")
          assert_operator bounds["page"], :<=, bounds["viewport"] + 1
        end
      end
      within_frame(find("iframe[data-wa-embedded-page]")) do
        click_button I18n.t("e23_requirements.save_review")
        assert_selector "[data-owner-review-set-version='2']", wait: 10
        assert_selector "[data-owner-review-client-source]", text: "Duplicates with concurrent requests"
        assert_selector "[data-owner-review-saved]", text: "Inspect concurrent requests"
        find("details[data-owner-review-history] > summary").click
        find("details[data-owner-review-history-version='2'] > summary").click
        assert_selector "[data-owner-review-history-version='2'] [data-owner-review-change='R-1']", text: "Inspect concurrent requests"
        find("header[data-wa-banner] a[href='#{project_intake_path(intake)}']").click
      end
      assert_no_selector "dialog.wa-page-dialog[open]"
      assert_current_path project_intake_path(intake)
      visit owner_requirements_path(intake, requirement_id: "R-1")
      assert_selector "[data-owner-review-saved]", text: "Inspect concurrent requests"
      assert_selector "[data-owner-review-set-version='2']"
      assert_checked_field "owner_review_needs_clarification", visible: :all
      assert_unchecked_field "owner_review_custom", visible: :all
      assert_equal 2, intake.intake_requirement_sets.count
      assert_equal 0, AiSpendEntry.count
      page.driver.browser.manage.window.resize_to(1440, 900)
    end
  ensure
    page.driver.browser.manage.window.resize_to(1440, 900)
  end

  test "client request lists update invitation and draft transitions without navigation" do
    owner = make_test_owner("lists-owner-#{SecureRandom.hex(4)}@example.test")
    workspace, = approved_profile_for(owner)
    client = make_test_client("lists-client-#{SecureRandom.hex(4)}@example.test")
    other = make_test_client("lists-other-#{SecureRandom.hex(4)}@example.test")

    visit sign_in_path
    fill_in "Email address", with: client.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path client_home_path, wait: 10
    visit addressed_client_invitations_path
    assert_selector "[data-wa-live-requests='client']"
    assert_no_selector "[data-client-invitation-id], [data-client-request-id]"
    page.execute_script("document.body.dataset.requestsAcceptance = 'same-document'")
    attributes = {
      seed_project_type: "rails_bugfix", seed_goal: "Private synthetic owner hypothesis",
      service_version_ids: [], expires_at: 48.hours.from_now
    }
    invite = workspace.client_request_invitations.create!(attributes.merge(
      seed_title: "Synthetic live request invitation", recipient_user: client,
      delivery_key: SecureRandom.hex(16), token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32))
    ))
    foreign = workspace.client_request_invitations.create!(attributes.merge(
      seed_title: "Foreign synthetic request invitation", recipient_user: other,
      delivery_key: SecureRandom.hex(16), token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32))
    ))
    selector = "[data-client-invitation-id='#{invite.id}']"
    page.execute_script("window.dispatchEvent(new Event('focus'))")
    assert_selector "#{selector} .wa-unread-count", text: "1", wait: 25
    assert_nil invite.reload.recipient_read_at
    assert_no_selector "[data-client-invitation-id='#{foreign.id}']"
    assert_no_text "Private synthetic owner hypothesis"
    intake = OwnerInvitations::Claim.call(invitation: invite, client: client)
    foreign_intake = OwnerInvitations::Claim.call(invitation: foreign, client: other)
    assert_kind_of ProjectIntake, intake
    assert_kind_of ProjectIntake, foreign_intake
    page.execute_script("window.dispatchEvent(new Event('focus'))")
    assert_selector "[data-client-request-id='#{intake.id}'] a[href='#{edit_client_request_path(intake)}']", wait: 25
    assert_no_selector "#{selector} .wa-unread-count"
    assert_no_selector "[data-client-request-id='#{foreign_intake.id}']"
    assert_selector "body[data-requests-acceptance='same-document']"
    assert_current_path addressed_client_invitations_path
  end

  test "client notification feed refreshes without replacing the document or consuming read receipts" do
    owner = make_test_owner("feed-owner-#{SecureRandom.hex(4)}@example.test")
    workspace, = approved_profile_for(owner)
    client = make_test_client("feed-client-#{SecureRandom.hex(4)}@example.test")
    other = make_test_client("feed-other-#{SecureRandom.hex(4)}@example.test")

    visit sign_in_path
    fill_in "Email address", with: client.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path client_home_path, wait: 10
    visit client_notifications_path(filter: "unread")
    assert_selector "[data-wa-live-notifications='unread']"
    assert_no_selector "[data-client-notification-id]"
    page.execute_script("document.body.dataset.feedAcceptance = 'same-document'")
    attributes = {
      seed_project_type: "rails_bugfix", seed_goal: "Private synthetic owner hypothesis",
      service_version_ids: [], expires_at: 48.hours.from_now
    }
    invite = workspace.client_request_invitations.create!(attributes.merge(
      seed_title: "Synthetic live feed invitation", recipient_user: client,
      delivery_key: SecureRandom.hex(16), token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32))
    ))
    foreign = workspace.client_request_invitations.create!(attributes.merge(
      seed_title: "Foreign synthetic invitation", recipient_user: other,
      delivery_key: SecureRandom.hex(16), token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32))
    ))
    page.execute_script("window.dispatchEvent(new Event('focus'))")
    assert_selector "[data-wa-live-notifications] [data-client-notification-id='#{invite.id}']", wait: 25
    assert_no_selector "[data-client-notification-id='#{foreign.id}']"
    assert_no_text "Private synthetic owner hypothesis"
    assert_nil invite.reload.recipient_read_at
    assert_selector "body[data-feed-acceptance='same-document']"
    invite.update!(recipient_read_at: Time.current)
    page.execute_script("window.dispatchEvent(new Event('focus'))")
    assert_no_selector "[data-client-notification-id='#{invite.id}']", wait: 25
    assert_selector "body[data-feed-acceptance='same-document']"
    assert_current_path client_notifications_path, ignore_query: true
    click_link I18n.t("notifications.all")
    assert_selector "[data-client-notification-id='#{invite.id}']"
    assert_no_selector "[data-client-notification-id='#{foreign.id}']"
  end

  test "client badges follow canonical unread changes without page navigation" do
    use_desktop_viewport!
    owner = make_test_owner("badge-owner-#{SecureRandom.hex(4)}@example.test")
    workspace, = approved_profile_for(owner)
    client = make_test_client("badge-client-#{SecureRandom.hex(4)}@example.test")

    visit sign_in_path
    fill_in "Email address", with: client.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path client_home_path, wait: 10
    badge = "header [data-wa-badge='client_invites']"
    assert_selector "#{badge}[hidden].d-none", visible: :all, count: 2
    page.execute_script("document.body.dataset.badgeAcceptance = 'same-document'")
    invite = workspace.client_request_invitations.create!(
      recipient_user: client, delivery_key: SecureRandom.hex(16),
      seed_title: "Synthetic badge invitation", seed_project_type: "rails_bugfix",
      seed_goal: "Synthetic private owner hypothesis", service_version_ids: [],
      expires_at: 48.hours.from_now,
      token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32))
    )
    page.execute_script("window.dispatchEvent(new Event('focus'))")
    assert_selector "#{badge}:not([hidden])", text: "1", count: 2, wait: 25
    assert_selector "nav.rc-mobile-dock--client [data-wa-badge='client_invites']:not([hidden])", text: "1", visible: :all
    assert_nil invite.reload.recipient_read_at
    invite.update!(recipient_read_at: Time.current)
    page.execute_script("window.dispatchEvent(new Event('focus'))")
    assert_selector "#{badge}[hidden].d-none", visible: :all, count: 2, wait: 25
    assert_selector "nav.rc-mobile-dock--client [data-wa-badge='client_invites'][hidden].d-none", visible: :all
    assert_selector "body[data-badge-acceptance='same-document']"
    assert_current_path client_home_path
  end

  test "client badge focus invalidation survives a stale in-flight authorized read" do
    use_desktop_viewport!
    owner = make_test_owner("badge-race-owner-#{SecureRandom.hex(4)}@example.test")
    workspace, = approved_profile_for(owner)
    client = make_test_client("badge-race-client-#{SecureRandom.hex(4)}@example.test")
    visit sign_in_path
    fill_in "Email address", with: client.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path client_home_path, wait: 10
    badge = "header [data-wa-badge='client_invites']"
    assert_selector "#{badge}[hidden].d-none", visible: :all, count: 2

    # Hold a real authorized zero-count response after receipt, then commit
    # the new invitation. Disable the periodic poll only in this regression
    # so an eventual poll cannot masquerade as the explicit focus refresh.
    assert page.evaluate_async_script(<<~JS), "expected a held authorized zero-count response"
      const done = arguments[arguments.length - 1]
      const deadline = performance.now() + 5000
      const prepare = () => {
        const control = window.Stimulus?.getControllerForElementAndIdentifier(document.body, "wa-badges")
        if (!control?.connected || control.abort || document.visibilityState !== "visible") {
          if (performance.now() >= deadline) { done(false); return }
          setTimeout(prepare, 10)
          return
        }
        const original = window.fetch
        const endpoint = new URL(control.urlValue, location.origin)
        const probe = { original, reads: 0 }
        window.__badgeRefreshProbe = probe
        window.clearInterval(control.timer)
        window.fetch = async function(input, options) {
          const url = new URL(input instanceof Request ? input.url : input, location.href)
          if (url.origin !== endpoint.origin || url.pathname !== endpoint.pathname) {
            return original.call(window, input, options)
          }
          const read = ++probe.reads
          if (read === 1) probe.firstSignal = options?.signal
          const response = await original.call(window, input, options)
          if (read === 1) {
            const data = await response.clone().json()
            if (data.role !== "client" || data.badges?.client_invites?.count !== 0) {
              done(false)
              return response
            }
            await new Promise(resolve => { probe.release = resolve; done(true) })
          }
          return response
        }
        control.refresh()
      }
      prepare()
    JS

    invite = workspace.client_request_invitations.create!(
      recipient_user: client, delivery_key: SecureRandom.hex(16),
      seed_title: "Synthetic concurrent badge invitation", seed_project_type: "rails_bugfix",
      seed_goal: "Synthetic private owner hypothesis", service_version_ids: [],
      expires_at: 48.hours.from_now,
      token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32))
    )
    assert page.evaluate_script(<<~JS), "focus must invalidate the older authorized read"
      (() => {
        const probe = window.__badgeRefreshProbe
        window.dispatchEvent(new Event("focus"))
        window.dispatchEvent(new Event("focus"))
        const invalidated = probe.firstSignal?.aborted === true
        probe.release()
        return invalidated
      })()
    JS
    assert_selector "#{badge}:not([hidden])", text: "1", count: 2, wait: 10
    assert_selector "nav.rc-mobile-dock--client [data-wa-badge='client_invites']:not([hidden])", text: "1", visible: :all
    assert_operator page.evaluate_script("window.__badgeRefreshProbe.reads"), :>=, 2
    assert_nil invite.reload.recipient_read_at
    assert_current_path client_home_path
  ensure
    page.execute_script(<<~JS)
      const probe = window.__badgeRefreshProbe
      if (probe) {
        probe.release?.()
        window.fetch = probe.original
        delete window.__badgeRefreshProbe
      }
    JS
  end

  test "compact composer sends selected contact a reviewed public proposal" do
    use_desktop_viewport!
    owner = make_test_owner("e2-compact-owner-#{SecureRandom.hex(4)}@example.test")
    workspace, _, _, capabilities = approved_profile_for(owner)
    client = make_test_client("e2-compact-client-#{SecureRandom.hex(4)}@example.test")
    contact = WorkspaceContact.record!(workspace_id: workspace.id, client_user_id: client.id)
    offering = OwnerServices::Catalogue.new(workspace: workspace).create_draft!(
      service_fields(capabilities.first, title: "Synthetic form repair")
    )
    version = offering.latest_version
    version.update!(approved_at: Time.current)
    offering.update!(approved_version: version, published_version: version)
    source = workspace.client_request_invitations.create!(
      seed_title: "Synthetic compact proposal", seed_project_type: "rails_bugfix",
      seed_goal: "Private synthetic owner hypothesis", service_version_ids: [version.id],
      expires_at: 1.hour.ago,
      token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32))
    )

    visit sign_in_path
    fill_in "Email address", with: owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path, wait: 10
    visit owner_invitations_path(from_invitation_id: source.id, contact_id: contact.id)
    assert_selector "details[data-wa-invitation-issue-target='editor']:not([open])"
    assert_field "recipient_email", with: client.email
    assert_selector "#known_contact option:checked[value='#{contact.id}']", visible: :all
    within(".wa-e2-entry__proposal") do
      assert_text source.seed_title
      assert_text version.title
      assert_no_text source.seed_goal
    end
    assert_selector "button[data-wa-invitation-issue-target='submit']"
    find("details[data-wa-invitation-issue-target='editor'] > summary").click
    assert_selector "details[data-wa-invitation-issue-target='editor'][open]"
    fill_in "proposal_approved_client_preview", with: "Reviewed synthetic public proposal"
    within(".wa-e2-entry__proposal") { assert_no_text "Reviewed synthetic public proposal" }
    find("#proposal_share_preview").check
    within(".wa-e2-entry__proposal") { assert_text "Reviewed synthetic public proposal" }
    find("details[data-wa-invitation-issue-target='editor'] > summary").click
    assert_selector "details[data-wa-invitation-issue-target='editor']:not([open])", wait: 3
    find("button[data-wa-invitation-issue-target='submit']").click
    assert_selector ".wa-invite-owner-artifact", wait: 10
    invite = workspace.client_request_invitations.find_by!(reissued_from_invitation_id: source.id)
    assert_current_path owner_invitation_path(invite)
    assert_equal client.id, invite.recipient_user_id
    assert_equal "Reviewed synthetic public proposal", invite.approved_client_preview
    assert_equal 1, workspace.workspace_contacts.where(client_user_id: client.id).count

    assert_operator page.evaluate_script("window.innerWidth"), :>=, 768
    begin
      click_button "Sign out"
    rescue Capybara::ElementNotFound
      # Report responsive geometry only, never the account or invitation data.
      state = page.evaluate_script(<<~JS)
        (() => {
          const tools = document.querySelector("header .wa-authenticated-tools");
          const form = tools?.querySelector("form.button_to");
          const button = form?.querySelector("button");
          const inspect = el => el ? {display: getComputedStyle(el).display,
            visibility: getComputedStyle(el).visibility, width: Math.round(el.getBoundingClientRect().width)} : null;
          return {innerWidth, innerHeight, mobile: matchMedia("(max-width: 767.98px)").matches,
            tools: inspect(tools), form: inspect(form), button: inspect(button)};
        })()
      JS
      warn "RC_SIGN_OUT_VISIBILITY_DIAGNOSTIC=#{JSON.generate(state)}"
      raise
    end
    visit sign_in_path
    fill_in "Email address", with: client.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path client_home_path, wait: 10
    visit client_notifications_path
    assert_selector "[data-client-notification-id='#{invite.id}']"
    within("[data-client-notification-id='#{invite.id}']") { click_button I18n.t("notifications.read_open") }
    assert_current_path addressed_client_invitation_path(invite), wait: 10
    within(".wa-e2-entry__proposal") do
      assert_text "Reviewed synthetic public proposal"
      assert_no_text source.seed_goal
    end
    assert invite.reload.recipient_read_at
    assert_equal 0, AiSpendEntry.count
  end

  test "invitation overwrite uses explicit shared confirmation without paid generation" do
    owner = make_test_owner("e2-overwrite-#{SecureRandom.hex(4)}@example.test")
    approved_profile_for(owner)
    visit sign_in_path
    fill_in "Email address", with: owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path
    visit owner_invitations_path

    # Synthetic DOM-only draft; no provider or persisted AI entry.
    page.execute_script(<<~JS)
      const section = document.querySelector('[data-controller="wa-invitation-ai"]');
      section.querySelector('[data-wa-invitation-ai-target="heading"]').textContent = "Synthetic heading";
      section.querySelector('[data-wa-invitation-ai-target="draft"]').textContent = "Synthetic replacement description";
      section.querySelector('[data-wa-invitation-ai-target="result"]').hidden = false;
      section.querySelector('[data-wa-invitation-ai-target="apply"]').disabled = false;
    JS
    fill_in "proposal_seed_goal", with: "Original synthetic description"
    find("[data-action='click->wa-invitation-ai#apply']").click
    assert_selector "dialog.wa-confirm-dialog[open][data-wa-confirm-kind='overwrite']"
    find("dialog.wa-confirm-dialog [data-wa-page-dialog-target='keepEditing']").click
    assert_field "proposal_seed_goal", with: "Original synthetic description"
    find("[data-action='click->wa-invitation-ai#apply']").click
    assert_selector "dialog.wa-confirm-dialog[open]"
    page.execute_script("document.getElementById('proposal_seed_goal').value = 'Newer synthetic input'")
    find("dialog.wa-confirm-dialog [data-action='wa-page-dialog#confirmDiscard']").click
    assert_no_selector "dialog.wa-confirm-dialog[open]"
    assert_field "proposal_seed_goal", with: "Newer synthetic input"
    find("[data-action='click->wa-invitation-ai#apply']").click
    find("dialog.wa-confirm-dialog [data-action='wa-page-dialog#confirmDiscard']").click
    assert_field "proposal_seed_goal", with: "Synthetic replacement description"

    fill_in "proposal_approved_client_preview", with: "Original synthetic preview"
    find("#proposal_share_preview").check
    find("[data-action='click->wa-invitation-ai#useClientPreview']").click
    assert_selector "dialog.wa-confirm-dialog[open][data-wa-confirm-kind='overwrite']"
    find("dialog.wa-confirm-dialog [data-wa-page-dialog-target='keepEditing']").click
    assert_field "proposal_approved_client_preview", with: "Original synthetic preview"
    assert_checked_field "proposal_share_preview"
    find("[data-action='click->wa-invitation-ai#useClientPreview']").click
    find("dialog.wa-confirm-dialog [data-action='wa-page-dialog#confirmDiscard']").click
    assert_field "proposal_approved_client_preview", with: /Synthetic replacement description/
    assert_unchecked_field "proposal_share_preview"
    assert_equal 0, AiSpendEntry.count
    assert_equal 0, ClientRequestInvitation.count
  end

  private

  # Do not retry a failed click or log form values/URLs. Distinguish an
  # intercepted visit, an incomplete navigation and an unexpected response.
  def assert_contextual_previous_saved_answer
    page.execute_script(<<~JS)
      const link = document.querySelector("[data-contextual-navigation='previous_question']")
      const expected = new URL(link.href)
      const initialForm = document.querySelector("#contextual-decision-form")
      const events = []
      const snapshot = () => {
        const section = document.querySelector("#contextual-decisions")
        const guard = section && window.Stimulus?.getControllerForElementAndIdentifier(section, "wa-contextual-navigation")
        const form = document.querySelector("#contextual-decision-form")
        return {
          pathMatches: location.pathname === expected.pathname,
          queryMatches: location.search === expected.search,
          sameForm: form === initialForm, formPresent: Boolean(form),
          retainPresent: Boolean(form?.querySelector("#option_id_retain")),
          guardPresent: Boolean(guard), guardFormMatches: Boolean(guard && guard.form === form),
          pending: guard?.pending === true, redirectPending: Boolean(guard?.redirect),
          dirty: guard?.form ? guard.dirty() : null,
          departing: guard?.departing === true,
          busy: document.documentElement.hasAttribute("aria-busy"),
          confirmationOpen: Boolean(document.querySelector("dialog.wa-confirm-dialog[open]"))
        }
      }
      const listener = event => {
        if (events.length >= 12) return
        const record = { type: event.type, state: snapshot(), prevented: event.defaultPrevented }
        events.push(record)
        queueMicrotask(() => { record.prevented = event.defaultPrevented })
      }
      const types = ["turbo:before-visit", "turbo:visit", "turbo:before-render", "turbo:render", "turbo:load", "turbo:submit-end"]
      types.forEach(type => document.addEventListener(type, listener, true))
      window.__contextualReturnProbe = { initial: snapshot(), events, snapshot, types, listener }
    JS
    find("[data-contextual-navigation='previous_question']").click
    assert_checked_field "option_id_retain", visible: :all
  rescue Minitest::Assertion
    begin
      state = page.evaluate_script(<<~JS)
        (() => {
          const probe = window.__contextualReturnProbe
          return probe ? { initial: probe.initial, events: probe.events, final: probe.snapshot() } : { probePresent: false }
        })()
      JS
      warn "RC_CONTEXTUAL_RETURN_DIAGNOSTIC=#{JSON.generate(state)}"
    rescue StandardError => error
      warn "RC_CONTEXTUAL_RETURN_DIAGNOSTIC_UNAVAILABLE=#{error.class}"
    end
    raise
  ensure
    page.execute_script(<<~JS)
      const probe = window.__contextualReturnProbe
      if (probe) {
        probe.types.forEach(type => document.removeEventListener(type, probe.listener, true))
        delete window.__contextualReturnProbe
      }
    JS
  end

end
