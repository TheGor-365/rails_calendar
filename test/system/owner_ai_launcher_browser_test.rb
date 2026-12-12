require "application_system_test_case"
require_relative "../support/owner_service_catalogue_test_data"

class OwnerAiLauncherBrowserTest < ApplicationSystemTestCase
  include OwnerServiceCatalogueTestData

  test "owner floating assistant is keyboard-operable and does not break mobile layouts" do
    owner = make_test_owner("ai-launcher-system@example.test")
    approved_profile_for(owner)
    visit sign_in_path
    fill_in "Email address", with: owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path

    visit owner_cabinet_path
    assert_selector "#owner-ai-dock"
    assert_no_selector ".wa-ai-dock__panel", visible: true
    find("#owner-ai-dock > summary").click
    assert_selector ".wa-ai-dock__panel", visible: true
    assert_selector "textarea#wa-dock-brief[rows='1']", visible: true
    brief = find("#wa-dock-brief")
    initial_height = brief.evaluate_script("this.getBoundingClientRect().height")
    assert_operator initial_height, :<=, 54
    brief.set(("Synthetic multiline assistant input\n" * 5).strip)
    Selenium::WebDriver::Wait.new(timeout: 3).until { brief.evaluate_script("this.getBoundingClientRect().height") > initial_height + 15 }
    # Exercise native WebDriver clear as well as actual keyboard deletion.
    # Clear can commit a change without the usual typing/input sequence.
    brief.evaluate_script(<<~JS)
      (() => {
        this.dataset.testInputEvents = "0";
        this.dataset.testChangeEvents = "0";
        this.addEventListener("input", () => this.dataset.testInputEvents = String(Number(this.dataset.testInputEvents) + 1));
        this.addEventListener("change", () => this.dataset.testChangeEvents = String(Number(this.dataset.testChangeEvents) + 1));
        return true;
      })()
    JS
    brief.set("")
    assert_equal "", brief.value
    begin
      Selenium::WebDriver::Wait.new(timeout: 3).until { brief.evaluate_script("this.getBoundingClientRect().height") <= initial_height + 2 }
    rescue Selenium::WebDriver::Error::TimeoutError
      geometry = brief.evaluate_script("({height: this.getBoundingClientRect().height, scrollHeight: this.scrollHeight, valueLength: this.value.length, inputEvents: this.dataset.testInputEvents, changeEvents: this.dataset.testChangeEvents})")
      flunk "AI brief failed to shrink after clear; initial=#{initial_height}, geometry=#{geometry.inspect}"
    end
    brief.set(("Synthetic keyboard deletion check\n" * 5).strip)
    Selenium::WebDriver::Wait.new(timeout: 3).until { brief.evaluate_script("this.getBoundingClientRect().height") > initial_height + 15 }
    brief.send_keys([:control, "a"], :backspace)
    assert_equal "", brief.value
    Selenium::WebDriver::Wait.new(timeout: 3).until { brief.evaluate_script("this.getBoundingClientRect().height") <= initial_height + 2 }
    # Clearing a viewport-capped field must also reset its local scrollbar.
    brief.set(("Synthetic bounded height input\n" * 35).strip)
    Selenium::WebDriver::Wait.new(timeout: 3).until do
      brief.evaluate_script("this.scrollHeight > this.clientHeight && getComputedStyle(this).overflowY === 'auto'")
    end
    assert_operator brief.evaluate_script("this.getBoundingClientRect().height"), :<=,
      brief.evaluate_script("parseFloat(getComputedStyle(this).maxHeight)") + 1
    brief.set("")
    assert_equal "", brief.value
    Selenium::WebDriver::Wait.new(timeout: 3).until do
      brief.evaluate_script("this.getBoundingClientRect().height") <= initial_height + 2 &&
        brief.evaluate_script("getComputedStyle(this).overflowY") == "hidden"
    end
    assert_no_selector "#owner-ai-dock .rc-field-label", visible: true
    assert_no_selector "#owner-ai-dock input[name=paid_consent][type=checkbox]", visible: :all
    assert_selector "#wa-dock-paid-consent[type=hidden][value='0']", visible: :all
    find("#owner-ai-dock > summary").send_keys(:escape)
    assert_no_selector ".wa-ai-dock__panel", visible: true
    find("#owner-ai-dock > summary").click
    find("#owner-ai-dock > summary").click
    assert_no_selector ".wa-ai-dock__panel", visible: true

    [390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 900)
      find("#owner-ai-dock > summary").click
      assert_selector ".wa-ai-dock__panel", visible: true
      bounds = page.evaluate_script("({page: document.documentElement.scrollWidth, viewport: innerWidth})")
      assert_operator bounds["page"], :<=, bounds["viewport"] + 1
      geometry = page.evaluate_script("(() => { const trigger = document.querySelector('#owner-ai-dock > summary'); const dock = document.querySelector('#owner-ai-dock .wa-ai-dock__panel'); const t=trigger.getBoundingClientRect(); const p=dock.getBoundingClientRect(); return { triggerWidth: t.width, panelLeft: p.left, panelRight: p.right, viewportWidth: innerWidth, pagePadding: parseFloat(getComputedStyle(document.querySelector('#main-content')).paddingBottom) }; })()")
      assert_operator geometry["triggerWidth"], :<=, 54
      assert_operator geometry["panelLeft"], :>=, 0
      assert_operator geometry["panelRight"], :<=, geometry["viewportWidth"] + 1
      assert_operator geometry["pagePadding"], :>=, 140
      find("#owner-ai-dock > summary").click
    end
    visit owner_services_path
    assert_selector "#owner-ai-dock"
    visit owner_ai_assistant_path
    assert_selector "#owner-ai-assistant"
  ensure
    page.driver.browser.manage.window.resize_to(1400, 900)
  end
  test "profile fill from workspace and floating navigation keeps the parent page" do
    owner = make_test_owner("ai-profile-fill-browser@example.test")
    visit sign_in_path
    fill_in "Email address", with: owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path

    find("#owner-practice-progress a[data-wa-navigation-action='profile_fill']").click
    assert_selector "dialog.wa-page-dialog[open]"
    assert_current_path workspace_path
    within_frame(find("dialog.wa-page-dialog iframe")) do
      assert_selector "#owner-practice #wa-profile-discovery"
      assert_no_selector "#owner-setup"
    end
    find("dialog.wa-page-dialog [data-action='wa-page-dialog#close']").click
    assert_no_selector "dialog.wa-page-dialog[open]"
    assert_current_path workspace_path

    visit owner_cabinet_path
    find("#owner-ai-dock > summary").click
    find("#owner-ai-dock .wa-ai-dock__find > summary").click
    within(".wa-ai-dock__navigation") do
      fill_in "wa-dock-command", with: "заполнить профиль"
      click_button "Navigate"
    end
    assert_selector "dialog.wa-page-dialog[open]"
    assert_current_path owner_cabinet_path
    within_frame(find("dialog.wa-page-dialog iframe")) do
      assert_selector "#wa-profile-discovery"
    end
    assert_equal 0, AiSpendEntry.count
    assert_equal 0, OwnerInterviewAnswer.count
  end

  test "bare service stem navigates from floating owner panel without AI consent or model call" do
    owner = make_test_owner("ai-navigation-stem-browser@example.test")
    approved_profile_for(owner)
    visit sign_in_path
    fill_in "Email address", with: owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path

    visit owner_ai_assistant_path
    find("#owner-ai-dock > summary").click
    find("#owner-ai-dock .wa-ai-dock__find > summary").click
    within(".wa-ai-dock__navigation") do
      fill_in "wa-dock-command", with: "услуг"
      click_button "Navigate"
    end
    assert_current_path owner_services_path
    assert_selector "#owner-services"

    find("#owner-ai-dock > summary").click
    find("#owner-ai-dock .wa-ai-dock__find > summary").click
    within(".wa-ai-dock__navigation") do
      fill_in "wa-dock-command", with: "кабин"
      click_button "Navigate"
    end
    assert_current_path owner_cabinet_path
  end


  test "AI studio navigation and responsive asymmetric knowledge board at 1440 390 and 320" do
    owner = make_test_owner("ai-studio-navigation-browser@example.test")
    approved_profile_for(owner)
    visit sign_in_path
    fill_in "Email address", with: owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path

    page.driver.browser.manage.window.resize_to(1440, 900)
    visit owner_cabinet_path
    assert_selector ".rc-nav-group a.wa-ai-nav-entry", visible: true
    find(".rc-nav-group a.wa-ai-nav-entry").click
    assert_current_path owner_ai_assistant_path
    assert_selector ".wa-ai-page__wayfinder a[href='#owner-ai-knowledge']"
    assert_selector ".wa-ai-knowledge__item--profile"
    assert_selector ".wa-ai-knowledge__item--documents"
    assert_selector ".wa-ai-knowledge__flow li", count: 3

    [390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 900)
      visit owner_cabinet_path
      assert_no_selector ".app-nav a.wa-ai-header-shortcut", visible: :all
      bounds = page.evaluate_script("({page:document.documentElement.scrollWidth, viewport:innerWidth})")
      assert_operator bounds["page"], :<=, bounds["viewport"] + 1
      find("#owner-ai-dock > summary").click
      find("#owner-ai-dock a.wa-ai-dock__workspace-link").click
      assert_current_path owner_ai_assistant_path
      assert_selector "nav.wa-ai-page__wayfinder a[href='#owner-ai-draft-library']"
      assert_selector "#owner-ai-knowledge .wa-ai-knowledge__item", count: 4
      widths = page.evaluate_script("({page:document.documentElement.scrollWidth, viewport:innerWidth})")
      assert_operator widths["page"], :<=, widths["viewport"] + 1
      find("#owner-ai-dock > summary").click
      assert_selector "#owner-ai-dock a.wa-ai-dock__workspace-link", visible: true
      find("#owner-ai-dock > summary").click
    end
  ensure
    page.driver.browser.manage.window.resize_to(1400, 900)
  end



  test "paid AI confirmation cancels stale input and preserves exact submitter without provider call" do
    owner = make_test_owner("ai-paid-confirm-browser@example.test")
    approved_profile_for(owner)
    visit sign_in_path
    fill_in "Email address", with: owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path

    # Intercept the real Turbo submission before its fetch reaches the server.
    # A mocked network boundary records only the synthetic form payload.
    OwnerIntelligence::Grok.stub(:enabled?, true) do
      visit owner_ai_assistant_path
      fill_in "wa-ai-brief", with: "Synthetic paid request for browser confirmation"
      button = "#owner-ai-assistant button[name='paid_consent'][value='1']"
      page.execute_script(<<~JS)
        window.waPaidTest = [];
        document.addEventListener("turbo:before-fetch-request", event => {
          const form = event.target;
          if (!(form instanceof HTMLFormElement) ||
              !form.querySelector("button[data-wa-confirm-kind='paid']")) return;
          event.preventDefault();
          window.waPaidTest.push(Array.from(event.detail.fetchOptions.body.entries()));
          form.dataset.waPaidIntercepted = String(window.waPaidTest.length);
        });
      JS
      find(button).click
      assert_selector "dialog.wa-confirm-dialog[open][data-wa-confirm-kind='paid']"
      find("dialog.wa-confirm-dialog [data-action='wa-page-dialog#cancelDiscard']").click
      assert_no_selector "dialog.wa-confirm-dialog[open]"
      assert_equal [], page.evaluate_script("window.waPaidTest")

      find(button).click
      assert_selector "dialog.wa-confirm-dialog[open]"
      page.execute_script("document.getElementById('wa-ai-brief').value = 'Changed synthetic paid request'")
      find("dialog.wa-confirm-dialog [data-action='wa-page-dialog#confirmDiscard']").click
      assert_no_selector "dialog.wa-confirm-dialog[open]"
      assert_equal [], page.evaluate_script("window.waPaidTest")

      find(button).click
      assert_selector "dialog.wa-confirm-dialog[open]"
      find("dialog.wa-confirm-dialog [data-action='wa-page-dialog#confirmDiscard']").click
      # Interception pauses perform() BEFORE requestStarted disables submitter.
      assert_selector "form[data-wa-paid-intercepted='1']"
      payloads = page.evaluate_script("window.waPaidTest")
      assert_equal 1, payloads.length
      assert_includes payloads.first, ["paid_consent", "1"]
      assert_includes payloads.first, ["brief", "Changed synthetic paid request"]
      assert_equal 0, AiSpendEntry.count
    end
  end

  test "floating paid action requires branded confirmation and fails closed on cancel or changed brief" do
    owner = make_test_owner("ai-dock-paid-confirm-browser@example.test")
    approved_profile_for(owner)
    visit sign_in_path
    fill_in "Email address", with: owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path

    OwnerIntelligence::Grok.stub(:enabled?, false) do
      visit owner_cabinet_path
      find("#owner-ai-dock > summary").click
      assert_selector "#owner-ai-dock .wa-ai-dock__submit[disabled]"
    end
    OwnerIntelligence::Grok.stub(:enabled?, true) do
      visit owner_cabinet_path
      find("#owner-ai-dock > summary").click
      assert_no_selector "#owner-ai-dock input[type=checkbox][name=paid_consent]", visible: :all
      assert_selector "#owner-ai-dock .wa-ai-dock__submit:not([disabled])"
      fill_in "wa-dock-brief", with: "Synthetic floating paid request"
      page.execute_script(<<~JS)
        window.waDockPaidTest = [];
        document.addEventListener("turbo:before-fetch-request", event => {
          const form = event.target;
          if (!(form instanceof HTMLFormElement) || !form.matches(".wa-ai-dock__form")) return;
          event.preventDefault();
          window.waDockPaidTest.push(Array.from(event.detail.fetchOptions.body.entries()));
          form.dataset.waDockPaidIntercepted = String(window.waDockPaidTest.length);
        });
      JS
      button = "#owner-ai-dock .wa-ai-dock__submit"
      find(button).click
      assert_selector "dialog.wa-confirm-dialog[open][data-wa-confirm-kind='paid']"
      find("dialog.wa-confirm-dialog [data-action='wa-page-dialog#cancelDiscard']").click
      assert_no_selector "dialog.wa-confirm-dialog[open]"
      assert_equal [], page.evaluate_script("window.waDockPaidTest")
      assert_selector "#owner-ai-dock[open]"
      assert_equal "0", page.evaluate_script("document.getElementById('wa-dock-paid-consent').value")

      find(button).click
      assert_selector "dialog.wa-confirm-dialog[open]"
      page.execute_script("document.getElementById('wa-dock-brief').value = 'Changed synthetic floating request'")
      find("dialog.wa-confirm-dialog [data-action='wa-page-dialog#confirmDiscard']").click
      assert_no_selector "dialog.wa-confirm-dialog[open]"
      assert_equal [], page.evaluate_script("window.waDockPaidTest")

      find(button).click
      assert_selector "dialog.wa-confirm-dialog[open]"
      find("dialog.wa-confirm-dialog [data-action='wa-page-dialog#confirmDiscard']").click
      assert_selector "form[data-wa-dock-paid-intercepted='1']"
      payloads = page.evaluate_script("window.waDockPaidTest")
      assert_equal 1, payloads.length
      assert_includes payloads.first, ["paid_consent", "1"]
      assert_includes payloads.first, ["brief", "Changed synthetic floating request"]
      assert_equal "0", page.evaluate_script("document.getElementById('wa-dock-paid-consent').value")
      assert_equal 0, AiSpendEntry.count
    end
  end

end
