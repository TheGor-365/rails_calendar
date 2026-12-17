require "test_helper"

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  driver = ENV["CI"] ? :headless_chrome : :chrome

  driven_by :selenium, using: driver, screen_size: [1400, 1400] do |options|
    if ENV["CI"] && ENV["WD_CHROME_PATH"].present?
      options.binary = ENV.fetch("WD_CHROME_PATH")
      options.add_argument("--no-sandbox")
      options.add_argument("--disable-dev-shm-usage")
    end
  end

  # Selenium reuses its window across tests; screen_size is only a driver
  # creation default. Desktop-specific assertions need their own precondition.
  def use_desktop_viewport!
    page.driver.browser.manage.window.resize_to(1400, 1400)
    assert_operator page.evaluate_script("window.innerWidth"), :>=, 768
  end

  # Keep the original visibility assertion. On failure distinguish viewport
  # leakage, responsive ancestor hiding and a cleared polling badge, without
  # printing page bodies, URLs, cookies, identities or arbitrary text.
  def assert_desktop_unread_badge
    assert_selector "header a.wa-inbox-nav .wa-unread-count", text: "1"
  rescue Minitest::Assertion
    begin
      state = page.evaluate_script(<<~JS)
        (() => {
          const inspectBadge = selector => {
            const node = document.querySelector(selector);
            if (!node) return null;
            const ancestors = [];
            for (let el = node; el && ancestors.length < 8; el = el.parentElement) {
              const style = getComputedStyle(el);
              const rect = el.getBoundingClientRect();
              ancestors.push({tag: el.tagName, display: style.display, visibility: style.visibility,
                opacity: style.opacity, hidden: el.hidden, dNone: el.classList.contains("d-none"),
                width: Math.round(rect.width), height: Math.round(rect.height)});
            }
            const text = node.textContent.trim();
            return {count: /^[0-9]+\\+?$/.test(text) ? text : null, empty: text === "", ancestors};
          };
          return {innerWidth, innerHeight, outerWidth, outerHeight,
            mobileMedia: matchMedia("(max-width: 767.98px)").matches,
            embedded: self !== top, visibility: document.visibilityState,
            badgePolling: document.body.hasAttribute("data-wa-badges-url-value"),
            desktop: inspectBadge("header a.wa-inbox-nav .wa-unread-count"),
            mobile: inspectBadge("nav.rc-mobile-dock--owner a.wa-inbox-mobile .wa-unread-count")};
        })()
      JS
      warn "RC_UNREAD_VISIBILITY_DIAGNOSTIC=#{JSON.generate(state)}"
    rescue StandardError => error
      warn "RC_UNREAD_VISIBILITY_DIAGNOSTIC_UNAVAILABLE=#{error.class}"
    end
    raise
  end
end
