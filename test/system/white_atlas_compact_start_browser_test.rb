require "application_system_test_case"

class WhiteAtlasCompactStartBrowserTest < ApplicationSystemTestCase
  PASSWORD = "compact-start-browser-password-2026".freeze

  test "owner mobile peer cards scroll locally while dock and complete email remain visible" do
    owner = User.create!(email: "compact-long-owner-account-for-mobile@example.test", role: "owner", password: PASSWORD)
    sign_in(owner)
    assert_current_path workspace_path
    assert_selector ".wa-account-identity__address", text: owner.email
    assert_selector ".ws-hub-metric", count: 3
    [400, 390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 900)
      assert_selector ".rc-mobile-dock--owner", visible: true
      assert_selector ".wa-account-identity__address", text: owner.email, visible: true
      assert_single_row_header(owner.email)
      assert_single_row_dock(".rc-mobile-dock--owner")
      assert_equal true, page.evaluate_script("(() => { const el = document.querySelector('.ws-hub-metrics'); return el.scrollWidth > el.clientWidth; })()")
      assert_no_body_overflow
    end
  ensure
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  test "client uses one row dock with central create and compact full width banner" do
    old_pilot = ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"]
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
    client = User.create!(email: "compact-long-client-account-for-mobile@example.test", role: "client", password: PASSWORD,
      email_verified_at: Time.current, signup_consent_at: Time.current, signup_policy_version: "compact-test")
    sign_in(client)
    assert_current_path client_home_path
    assert_selector ".wa-account-identity__address", text: client.email
    assert_selector ".wa-account-identity .wa-verified"
    assert_selector "#client-cabinet a[href='#{new_client_request_path}']", count: 1
    assert_selector ".wa-client-home__empty"
    [400, 390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 900)
      assert_selector ".rc-mobile-dock--client", visible: true
      assert_selector ".wa-account-identity__address", text: client.email, visible: true
      assert_single_row_header(client.email)
      assert_single_row_dock(".rc-mobile-dock--client")
      assert_selector ".rc-mobile-dock--client a:nth-child(3).rc-mobile-dock-item--create"
      assert_no_body_overflow
    end
  ensure
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = old_pilot
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  private

  def sign_in(user)
    visit sign_in_path
    fill_in "Email address", with: user.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
  end

  def assert_single_row_dock(selector)
    tops = page.evaluate_script("Array.from(document.querySelectorAll(#{selector.to_json} + ' .rc-mobile-dock-item')).map(el => Math.round(el.getBoundingClientRect().top))")
    assert_equal 5, tops.size
    assert_operator tops.max - tops.min, :<=, 2
  end

  def assert_single_row_header(email)
    assert_no_selector ".wa-ai-header-shortcut", visible: :all
    bounds = page.evaluate_script(<<~JS)
      (() => {
        const nav = document.querySelector(".wa-authenticated-nav");
        const brand = nav.querySelector(".app-brand").getBoundingClientRect();
        const chip = nav.querySelector(".wa-account-identity").getBoundingClientRect();
        const address = nav.querySelector(".wa-account-identity__address");
        const right = nav.getBoundingClientRect().right - parseFloat(getComputedStyle(nav).paddingRight);
        return { nowrap: getComputedStyle(nav).flexWrap === "nowrap", brandRight: brand.right,
          chipLeft: chip.left, chipRight: chip.right, right: right,
          rowDelta: Math.abs((brand.top + brand.bottom) / 2 - (chip.top + chip.bottom) / 2),
          email: address.textContent.trim(), scrollable: getComputedStyle(address).overflowX === "auto",
          focusable: address.tabIndex === 0 };
      })()
    JS
    assert bounds["nowrap"]
    assert_operator bounds["brandRight"], :<=, bounds["chipLeft"] + 1
    assert_in_delta bounds["right"], bounds["chipRight"], 2
    assert_operator bounds["rowDelta"], :<=, 2
    assert_equal email, bounds["email"]
    assert bounds["scrollable"]
    assert bounds["focusable"]
  end

  def assert_no_body_overflow
    bounds = page.evaluate_script("({page: document.documentElement.scrollWidth, viewport: innerWidth})")
    assert_operator bounds["page"], :<=, bounds["viewport"] + 1
  end
end
