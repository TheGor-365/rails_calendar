require "application_system_test_case"
require_relative "../support/owner_service_catalogue_test_data"

class SavedTaskProjectionRefreshTest < ApplicationSystemTestCase
  include OwnerServiceCatalogueTestData

  setup do
    @old_pilot = ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"]
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
    @owner = make_test_owner("saved-task-refresh@example.test")
    @workspace = @owner.create_owner_workspace!
    visit sign_in_path
    fill_in "Email address", with: @owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path
  end

  teardown do
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = @old_pilot
  end

  test "workspace refreshes saved records and bound invitation transitions without replacing navigation" do
    use_desktop_viewport!
    approved_profile_for(@owner)
    first = create_task("Synthetic workspace first")
    visit workspace_path
    assert_selector "[data-wa-saved-task-surface='workspace']"
    assert_selector "[data-invitation-draft-id='#{first.id}']"
    page.execute_script(<<~JS)
      window.__workspaceDrafts = document.querySelector("[aria-labelledby='owner-invitation-drafts-heading']");
      window.__workspaceOutgoing = document.querySelector("[aria-labelledby='ws-outgoing']");
      window.__workspaceUpcoming = document.querySelector("[aria-labelledby='ws-upcoming']");
      window.__workspaceBanner = document.querySelector(".ws-hub-header");
      document.querySelector("[data-invitation-draft-id] a").focus();
    JS
    second = create_task("Synthetic workspace second")
    page.execute_script("window.dispatchEvent(new Event('wa:saved-task-committed'))")
    assert_owner_activity_badge(2)
    assert_no_selector "[data-invitation-draft-id='#{second.id}']", wait: 0
    refresh_calendar
    assert_selector "[data-invitation-draft-id='#{second.id}']", wait: 10

    recipient = make_test_client("workspace-refresh-recipient@example.test")
    draft = @workspace.invitation_draft_sessions.create!(creation_key: SecureRandom.hex(16),
      title: "Synthetic workspace delivery", goal: "Private synthetic source", locale: "en", state: "ready")
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace,
      allow_private_classifications: true)
    row = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version,
      context: context, payload: { "title" => draft.title, "blocks" => [{
        "id" => "R-1", "section" => "scope", "status" => "proposed",
        "human" => "Review a synthetic form.", "technical" => "Check validation.", "evidence_ids" => []
      }] })
    invitation = InvitationDraft::AddressedDelivery.call(owner: @owner, draft: draft,
      recipient_id: recipient.id, revision: draft.reload.lock_version, document_number: row.number,
      package_digest: row.package_digest, client_digest: row.client_digest,
      project_type: "rails_bugfix", delivery_key: SecureRandom.hex(16), share_approved: true)
    refresh_calendar
    assert_selector "[aria-labelledby='ws-outgoing'] a[href='#{owner_invitation_path(invitation)}']", wait: 10
    prior_revision = find("[data-wa-saved-task-surface='workspace']")["data-wa-saved-task-revision"]
    intake = OwnerInvitations::Claim.call(invitation: invitation, client: recipient)
    assert_kind_of ProjectIntake, intake
    intake.update!(title: "Unsubmitted synthetic private client edit")
    refresh_calendar
    assert_selector "[data-wa-saved-task-surface='workspace']:not([data-wa-saved-task-revision='#{prior_revision}'])", wait: 10
    assert_no_selector "a[href='#{project_intake_path(intake)}']", wait: 0
    assert_no_text "Unsubmitted synthetic private client edit"
    assert_equal "0", all(".ws-hub-metric strong")[1].text
    assert_current_path workspace_path
    assert page.evaluate_script(<<~JS)
      document.querySelector("[aria-labelledby='owner-invitation-drafts-heading']") === window.__workspaceDrafts &&
      document.querySelector("[aria-labelledby='ws-outgoing']") === window.__workspaceOutgoing &&
      document.querySelector("[aria-labelledby='ws-upcoming']") === window.__workspaceUpcoming &&
      document.querySelector(".ws-hub-header") === window.__workspaceBanner
    JS
  end

  test "library and journal refresh authorized results without replacing filters" do
    first = create_task("Synthetic refresh first")
    visit owner_artifacts_path(kind: "invitation_draft", q: "Synthetic refresh")
    assert_selector "[data-invitation-draft-id='#{first.id}']"
    field = find("#wa-library-search")
    field.click
    page.execute_script("window.__savedFilter = document.querySelector('#wa-library-search')")
    second = create_task("Synthetic refresh second")
    page.execute_script("window.dispatchEvent(new Event('wa:saved-task-committed'))")
    assert_selector "[data-invitation-draft-id='#{second.id}']", wait: 10
    assert_selector "[data-wa-library-target='count']", text: "2", exact_text: true
    assert_equal "Synthetic refresh", field.value
    assert page.evaluate_script("document.activeElement === window.__savedFilter && document.querySelector('#wa-library-search') === window.__savedFilter")

    visit owner_activity_events_path(kind: "invitation_draft", q: "Synthetic refresh")
    assert_selector "#activity-results [data-saved-task-event-id]", count: 2
    page.execute_script("window.__savedJournalFilter = document.querySelector('.wa-activity-journal__filters input[name=q]')")
    third = create_task("Synthetic refresh third")
    page.execute_script("document.activeElement.blur(); window.dispatchEvent(new Event('wa:saved-task-committed'))")
    assert_selector "#activity-results a[href='#{owner_invitation_composer_path(draft_id: third.id)}']", wait: 10
    assert_selector "#activity-results [data-saved-task-event-id]", count: 3
    assert page.evaluate_script("document.querySelector('.wa-activity-journal__filters input[name=q]') === window.__savedJournalFilter")
    assert_equal "Synthetic refresh", find(".wa-activity-journal__filters input[name=q]").value
  end

  test "calendar month day and hour refresh without navigation or replacing creation controls" do
    freeze_time do
      # This assertion targets the desktop grid; mobile uses the agenda.
      use_desktop_viewport!
      first = create_task("Synthetic calendar first")
      date = first.created_at.in_time_zone.to_date
      hour = first.created_at.in_time_zone.hour

      visit root_path(start_date: date.iso8601)
      assert_selector "[data-wa-saved-task-surface='calendar-month']"
      assert_selector ".calendar-grid a[href='#{owner_invitation_composer_path(draft_id: first.id)}']"
      page.execute_script("window.__calendarScroll = document.querySelector('.calendar-scroll-region')")
      second = create_task("Synthetic calendar second")
      refresh_calendar
      assert_selector ".calendar-grid a[href='#{owner_invitation_composer_path(draft_id: second.id)}']", wait: 10
      assert_current_path root_path(start_date: date.iso8601)
      assert page.evaluate_script("document.querySelector('.calendar-scroll-region') === window.__calendarScroll")

      visit calendar_day_path(date: date.iso8601)
      assert_selector "[data-wa-saved-task-surface='calendar-day']"
      page.execute_script("window.__calendarScroll = document.querySelector('.rc-day-scroll'); window.__calendarDialog = document.querySelector('.wa-calendar-dialog')")
      page.execute_script("window.__calendarDialog.showModal(); document.querySelector('#wa-calendar-title').value = 'Unsaved synthetic consultation'")
      third = create_task("Synthetic calendar third")
      refresh_calendar
      assert_selector "[data-wa-badge='owner_activity']", text: "3", exact_text: true, wait: 10
      assert_no_selector ".wa-calendar-day-recap a[href='#{owner_invitation_composer_path(draft_id: third.id)}']", wait: 0
      assert_equal "Unsaved synthetic consultation", find("#wa-calendar-title").value
      page.execute_script("window.__calendarDialog.close()")
      refresh_calendar
      assert_selector ".wa-calendar-day-recap a[href='#{owner_invitation_composer_path(draft_id: third.id)}']", wait: 10
      assert page.evaluate_script("document.querySelector('.rc-day-scroll') === window.__calendarScroll && document.querySelector('.wa-calendar-dialog') === window.__calendarDialog")
      assert_current_path calendar_day_path(date: date.iso8601)

      visit calendar_hour_path(date: date.iso8601, hour: hour)
      assert_selector "[data-wa-saved-task-surface='calendar-hour']"
      fourth = create_task("Synthetic calendar fourth")
      refresh_calendar
      assert_selector ".wa-calendar-hour-details a[href='#{owner_invitation_composer_path(draft_id: fourth.id)}']", wait: 10
      assert_current_path calendar_hour_path(date: date.iso8601, hour: hour)
    end
  end

  test "open hour dialog refreshes through parent polling across browser windows" do
    freeze_time do
      first = create_task("Synthetic embedded first")
      date = first.created_at.in_time_zone.to_date
      hour = first.created_at.in_time_zone.hour
      visit calendar_day_path(date: date.iso8601)
      find(".rc-time-axis a[href='#{calendar_hour_path(date: date.iso8601, hour: hour)}']").click
      assert_selector "dialog.wa-page-dialog[open]"
      within_frame(find("iframe[data-wa-embedded-page]")) do
        assert_selector ".wa-calendar-hour-details a[href='#{owner_invitation_composer_path(draft_id: first.id)}']"
        page.execute_script("window.__embeddedIdentity = document.querySelector('.surface-panel'); document.activeElement.blur()")
      end

      second = nil
      other = open_new_window
      begin
        within_window(other) do
          visit owner_artifacts_path(kind: "invitation_draft")
          second = create_task("Synthetic embedded second")
          page.execute_script("window.dispatchEvent(new Event('wa:saved-task-committed'))")
          assert_selector "[data-invitation-draft-id='#{second.id}']", wait: 10
        end
        # No synthetic event in the receiving window: focus/visibility or the
        # existing parent interval must drive the real iframe read.
        assert_selector "dialog.wa-page-dialog[open]"
        within_frame(find("iframe[data-wa-embedded-page]")) do
          assert_selector ".wa-calendar-hour-details a[href='#{owner_invitation_composer_path(draft_id: second.id)}']", wait: 30
          assert page.evaluate_script("document.querySelector('.surface-panel') === window.__embeddedIdentity")
        end
        assert_current_path calendar_day_path(date: date.iso8601)
        assert_selector "dialog.wa-page-dialog[open]", count: 1
      ensure
        other.close
      end
    end
  end

  test "parent access denial clears an open private projection in its iframe" do
    first = create_task("Synthetic embedded private")
    date = first.created_at.in_time_zone.to_date
    hour = first.created_at.in_time_zone.hour
    visit calendar_day_path(date: date.iso8601)
    find(".rc-time-axis a[href='#{calendar_hour_path(date: date.iso8601, hour: hour)}']").click
    within_frame(find("iframe[data-wa-embedded-page]")) do
      assert_selector ".wa-calendar-hour-details a[href='#{owner_invitation_composer_path(draft_id: first.id)}']"
    end
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "false"
    page.execute_script("window.dispatchEvent(new Event('wa:saved-task-committed'))")
    within_frame(find("iframe[data-wa-embedded-page]")) do
      assert_no_selector ".wa-calendar-hour-details", wait: 10
      assert_no_selector "[data-wa-saved-task-surface]"
    end
  end

  test "long saved task labels wrap and Journal select retains shared geometry" do
    title = "Synthetic extended task title — " + ("LocalizedLongWord" * 4)
    draft = create_task(title)
    date = draft.created_at.in_time_zone.to_date
    path = owner_invitation_composer_path(draft_id: draft.id)
    visit root_path(start_date: date.iso8601)
    desktop = ".calendar-grid a[href='#{path}'] .wa-calendar-event-label"
    mobile = "#month-events a[href='#{path}'] .wa-calendar-event-label"
    [1440, 1280, 768, 430, 390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 1000)
      selector = width >= 768 ? desktop : mobile
      assert_selector selector, text: "##{draft.id} · #{title}", exact_text: true
      assert page.evaluate_script(<<~JS, selector)
        (function(selector) {
          const node = document.querySelector(selector);
          const r = node.getBoundingClientRect();
          const parent = node.closest("a").getBoundingClientRect();
          return r.width > 0 && node.scrollWidth <= node.clientWidth + 1 &&
            r.left >= parent.left - 1 && r.right <= parent.right + 1 &&
            r.top >= parent.top - 1 && r.bottom <= parent.bottom + 1 &&
            document.documentElement.scrollWidth <= innerWidth + 1;
        })(arguments[0])
      JS
    end

    visit owner_activity_events_path(kind: "invitation_draft")
    trigger = ".wa-activity-journal__filters .rc-select-trigger"
    assert_selector trigger
    [1440, 1280, 768, 430, 390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 1000)
      assert page.evaluate_script(<<~JS)
        (() => {
          const button = document.querySelector(".wa-activity-journal__filters .rc-select-trigger");
          const label = button.querySelector(".rc-select-display").getBoundingClientRect();
          const caret = button.querySelector(".rc-select-caret").getBoundingClientRect();
          const bounds = button.getBoundingClientRect();
          return getComputedStyle(button).display === "flex" &&
            caret.left >= label.right - 1 && caret.right <= bounds.right + 1 &&
            caret.top >= bounds.top - 1 && caret.bottom <= bounds.bottom + 1 &&
            document.documentElement.scrollWidth <= innerWidth + 1;
        })()
      JS
    end
    find(trigger).click
    assert_selector ".rc-select-menu[role='listbox']", visible: true
    find(trigger).send_keys(:escape)
    assert_selector "#{trigger}[aria-expanded='false']"
    assert_selector "#activity-results a[href='#{path}']"
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "day hour disclosure stays inside the fixed canvas at both ends of the day" do
    date = Date.new(2026, 11, 30)
    drafts = {}
    [0, 22, 23].each do |hour|
      travel_to(Time.zone.local(date.year, date.month, date.day, hour, 30)) do
        drafts[hour] = create_task("Synthetic calendar disclosure #{hour}")
        8.times { |i| create_task("Synthetic long disclosure row #{i} " + ("LongWord" * 8)) } if hour == 23
      end
    end
    visit calendar_day_path(date: date.iso8601)
    [1440, 1280, 768, 430, 390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 1000)
      hours = [1440, 390].include?(width) ? [0, 22, 23] : [23]
      hours.each do |hour|
        selector = ".wa-calendar-hour-activity[data-calendar-hour='#{hour}']"
        summary = find("#{selector} > summary")
        page.execute_script("arguments[0].scrollIntoView({block:'center', inline:'nearest'})", summary)
        settle_hour_disclosure(selector)
        before = page.evaluate_script(<<~JS, selector)
          (function(selector) {
            const card = document.querySelector(selector);
            return [card.offsetTop, card.offsetHeight, card.closest(".rc-day-canvas").offsetHeight];
          })(arguments[0])
        JS
        summary.send_keys(:space)
        assert_selector "#{selector}[open]"
        assert_selector "#{selector} .wa-calendar-hour-activity__entry", count: hour == 23 ? 9 : 1
        settle_hour_disclosure(selector)
        geometry = page.evaluate_script(<<~JS, selector, before, hour)
          (function(selector, before, hour) {
            const card = document.querySelector(selector);
            const canvas = card.closest(".rc-day-canvas");
            const summary = card.querySelector("summary").getBoundingClientRect();
            const body = card.querySelector(".wa-calendar-hour-activity__body");
            const panel = body.getBoundingClientRect();
            const bounds = canvas.getBoundingClientRect();
            const checks = {
              anchor: card.offsetTop === before[0],
              summaryHeight: card.offsetHeight === before[1],
              canvasHeight: canvas.offsetHeight === before[2],
              nonempty: panel.height > 0,
              verticalBounds: panel.top >= bounds.top && panel.bottom <= bounds.bottom,
              horizontalBounds: panel.left >= bounds.left && panel.right <= bounds.right + 1,
              direction: hour >= 12 ? panel.bottom <= summary.top : panel.top >= summary.bottom,
              pageWidth: document.documentElement.scrollWidth <= innerWidth + 1,
              internalScroll: hour !== 23 || body.scrollHeight > body.clientHeight
            };
            return { checks, before, after: [card.offsetTop, card.offsetHeight, canvas.offsetHeight],
              panel: panel.toJSON(), summary: summary.toJSON(), bounds: bounds.toJSON(),
              viewport: [innerWidth, innerHeight], pageWidth: document.documentElement.scrollWidth,
              scroll: [body.scrollHeight, body.clientHeight] };
          })(arguments[0], arguments[1], arguments[2])
        JS
        failed = geometry.fetch("checks").reject { |_, passed| passed }
        assert_empty failed, "Hour #{hour}, requested width #{width}: #{geometry.inspect}"
        summary.send_keys(:space)
        assert_no_selector "#{selector}[open]"
        settle_hour_disclosure(selector)
      end
    end
    selector = ".wa-calendar-hour-activity[data-calendar-hour='23']"
    summary = find("#{selector} > summary")
    page.execute_script("arguments[0].scrollIntoView({block:'center', inline:'nearest'})", summary)
    summary.click
    assert_selector "#{selector}[open]"
    settle_hour_disclosure(selector)
    link = find("#{selector} a[href='#{owner_invitation_composer_path(draft_id: drafts.fetch(23).id)}']")
    page.execute_script("arguments[0].scrollIntoView({block:'center', inline:'nearest'})", link)
    link.click
    assert_current_path owner_invitation_composer_path(draft_id: drafts.fetch(23).id)
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "mobile calendar banners use compact accessible icon controls without changing desktop labels" do
    date = Date.new(2026, 12, 3)
    [root_path(start_date: date.iso8601), calendar_day_path(date: date.iso8601),
     calendar_hour_path(date: date.iso8601, hour: 22)].each do |path|
      visit path
      [390, 320, 1440].each do |width|
        page.driver.browser.manage.window.resize_to(width, 1000)
        assert_selector ".wa-banner--calendar .wa-banner__actions > a.rc-action"
        geometry = page.evaluate_script(<<~JS)
          (() => {
            const banner = document.querySelector(".wa-banner--calendar");
            const buttons = [...banner.querySelectorAll(".wa-banner__actions > a.rc-action, .wa-calendar-create-menu__details > summary")].filter(el => el.getClientRects().length);
            return {viewport: innerWidth, pageWidth: document.documentElement.scrollWidth,
              buttons: buttons.map(el => {
                const label = el.querySelector(".rc-action-label");
                const rect = el.getBoundingClientRect();
                return {name: (el.getAttribute("aria-label") || label.textContent).trim(),
                  labelWidth: label.getBoundingClientRect().width,
                  width: rect.width, height: rect.height,
                  inside: rect.left >= 0 && rect.right <= innerWidth + 1};
              }),
              meta: [...banner.querySelectorAll(".wa-calendar-banner-meta")].map(el => getComputedStyle(el).display)};
          })()
        JS
        assert_operator geometry.fetch("buttons").length, :>, 0
        geometry.fetch("buttons").each do |button|
          assert button.fetch("name").present?
          assert button.fetch("inside"), geometry.inspect
          if width < 576
            assert_operator button.fetch("labelWidth"), :<=, 1
            assert_operator button.fetch("width"), :>=, 44
            assert_operator button.fetch("height"), :>=, 44
          else
            assert_operator button.fetch("labelWidth"), :>, 1
          end
        end
        if width < 576
          assert_operator geometry.fetch("pageWidth"), :<=, geometry.fetch("viewport") + 1
          assert geometry.fetch("meta").all? { |display| display == "grid" }
        end
      end
    end
    visit root_path(start_date: date.iso8601)
    page.driver.browser.manage.window.resize_to(320, 1000)
    find(".wa-banner--calendar .wa-calendar-create-menu__details > summary").click
    assert_selector ".wa-calendar-create-menu__details[open] .wa-calendar-create-menu__items .rc-action-label", minimum: 1
    assert_operator page.evaluate_script("document.querySelector('.wa-calendar-create-menu__items .rc-action-label').getBoundingClientRect().width"), :>, 1
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  private

  # Preserve the original assertion. Capture only bounded state on failure;
  # never log participant IDs, URLs, cookies, records, response bodies or text.
  def assert_owner_activity_badge(expected)
    assert_selector "[data-wa-badge='owner_activity']", text: expected.to_s, exact_text: true, wait: 10
  rescue Minitest::Assertion
    begin
      state = page.evaluate_script(<<~JS)
        (() => {
          const body = document.body;
          const control = window.Stimulus?.getControllerForElementAndIdentifier(body, "wa-badges");
          const root = body.querySelector("[data-wa-saved-task-surface]");
          const endpoint = body.dataset.waBadgesUrlValue;
          const badgePath = endpoint ? new URL(endpoint, location.origin).pathname : null;
          const resources = performance.getEntriesByType("resource").filter(entry => {
            try { return badgePath && new URL(entry.name).pathname === badgePath; }
            catch (_) { return false; }
          }).slice(-8).map(entry => ({
            status: entry.responseStatus ?? null,
            duration: Math.round(entry.duration),
            redirected: entry.redirectEnd > 0
          }));
          return {
            viewport: [innerWidth, innerHeight], visibility: document.visibilityState,
            focused: document.hasFocus(), embedded: self !== top,
            endpointPresent: Boolean(endpoint), controllerPresent: Boolean(control),
            connected: control?.connected === true, submitting: control?.submitting === true,
            refreshPending: control?.saveRefreshPending === true, inFlight: Boolean(control?.abort),
            aborted: control?.abort?.signal.aborted === true,
            surfacePresent: Boolean(root), revisionPresent: Boolean(root?.dataset.waSavedTaskRevision),
            sameWorkspaceSection: document.querySelector("[aria-labelledby='owner-invitation-drafts-heading']") === window.__workspaceDrafts,
            badges: [...body.querySelectorAll("[data-wa-badge='owner_activity']")].map(node => {
              const value = node.textContent.trim();
              return {count: /^[0-9]+\\+?$/.test(value) ? value : null, empty: value === "",
                hidden: node.hidden, dNone: node.classList.contains("d-none"),
                visible: node.getClientRects().length > 0,
                parentDisplay: getComputedStyle(node.parentElement).display};
            }), resources
          };
        })()
      JS
      scoped = ActivityEvent.visible_for_owner(include_saved_tasks: true).where(workspace_id: @workspace.id)
      state["canonical_unread"] = scoped.where.not(id: ActivityEventRead.where(owner_user_id: @owner.id).select(:activity_event_id)).count
      warn "RC_OWNER_ACTIVITY_DIAGNOSTIC=#{JSON.generate(state)}"
    rescue StandardError => error
      warn "RC_OWNER_ACTIVITY_DIAGNOSTIC_UNAVAILABLE=#{error.class}"
    end
    raise
  end

  # Measure the settled native disclosure, not a transient discrete
  # content-visibility transition or an unfinished viewport resize.
  def settle_hour_disclosure(selector)
    page.evaluate_async_script(<<~JS, selector)
      const selector = arguments[0];
      const done = arguments[arguments.length - 1];
      const frame = () => new Promise(resolve => requestAnimationFrame(resolve));
      (async () => {
        await frame();
        await frame();
        const card = document.querySelector(selector);
        await Promise.allSettled(card.getAnimations({subtree: true}).map(animation => animation.finished));
        await frame();
        await frame();
        done(true);
      })();
    JS
  end

  def refresh_calendar
    page.execute_script("document.activeElement.blur(); window.dispatchEvent(new Event('wa:saved-task-committed'))")
  end

  def create_task(title)
    InvitationDraftSession.transaction(requires_new: true) do
      draft = @workspace.invitation_draft_sessions.create!(creation_key: SecureRandom.hex(16),
        title: title, goal: "Synthetic private task", locale: "en")
      Activity::Recorder.record_saved_task!(workspace: @workspace, draft: draft, action: :created)
      draft
    end
  end
end
