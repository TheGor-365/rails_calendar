require "application_system_test_case"
require "base64"
require "tempfile"
require_relative "../support/owner_service_catalogue_test_data"

class OwnerAvatarEditorBrowserTest < ApplicationSystemTestCase
  include OwnerServiceCatalogueTestData

  PNG = "iVBORw0KGgoAAAANSUhEUgAAAEAAAAAgCAIAAAAt/+nTAAAAQ0lEQVR4nO3PQQ3AIADAQEADWjGB6YngcVnSU9DOfc/4s6UDXjWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oH015wFVe6iKsAAAAABJRU5ErkJggg==".freeze

  test "owner edits 1-to-1 avatar through compact pencil popover without a full-width panel" do
    # This desktop scenario must not inherit the viewport of a preceding system test.
    page.driver.browser.manage.window.resize_to(1400, 900)
    owner = make_test_owner("avatar-editor-browser@example.test")
    visit sign_in_path
    fill_in "Email address", with: owner.email
    fill_in "Password", with: PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path

    visit owner_cabinet_path
    assert_selector ".ws-account-avatar-frame"
    assert_no_selector ".ws-account-avatar-panel"
    assert_selector "summary.ws-avatar-edit-trigger"
    assert_no_selector ".ws-avatar-edit-panel", visible: true

    find("summary.ws-avatar-edit-trigger").click
    assert_selector ".ws-avatar-edit-panel", visible: true
    assert_selector "#owner-avatar-form"

    Tempfile.create(["avatar-browser-", ".png"]) do |tmp|
      tmp.binmode
      tmp.write(Base64.strict_decode64(PNG))
      tmp.flush
      attach_file "owner-avatar-file", tmp.path
      begin
        assert_text "Square image prepared. Ready to save."
        assert_selector ".ws-avatar-edit-crop-preview__image", visible: true do
          page.evaluate_script(<<~JS)
            (() => {
              const img = document.querySelector(".ws-avatar-edit-crop-preview__image");
              return !!img && img.complete && img.naturalWidth === 512 && img.naturalHeight === 512;
            })()
          JS
        end
      rescue Minitest::Assertion => error
        # No file contents, object URLs, credentials or account data in CI diagnostics.
        state = page.evaluate_script(<<~JS)
          (() => {
            const frame = document.querySelector("#owner-avatar");
            const details = frame?.querySelector(".ws-avatar-edit");
            const panel = frame?.querySelector(".ws-avatar-edit-panel");
            const img = frame?.querySelector(".ws-avatar-edit-crop-preview__image");
            const status = frame?.querySelector(".ws-avatar-edit-status");
            const submit = frame?.querySelector("button[type=submit]");
            const describe = el => {
              if (!el) return null;
              const r = el.getBoundingClientRect(), css = getComputedStyle(el);
              return {hidden: el.hidden, display: css.display, visibility: css.visibility,
                      opacity: css.opacity, x: r.x, y: r.y, width: r.width, height: r.height};
            };
            return {viewport: [innerWidth, innerHeight], scroll: [scrollX, scrollY],
                    detailsOpen: details?.open, panel: describe(panel),
                    previewContainer: describe(img?.parentElement), preview: describe(img),
                    complete: img?.complete, naturalWidth: img?.naturalWidth,
                    naturalHeight: img?.naturalHeight, sourcePresent: !!img?.getAttribute("src"),
                    statusPresent: !!status?.textContent, submitDisabled: submit?.disabled};
          })()
        JS
        flunk "#{error.message}\nAvatar preview diagnostic: #{state.inspect}"
      end
      assert_no_selector ".ws-account-avatar-frame > img.ws-account-avatar"
      click_button "Upload avatar"
    end

    assert_current_path owner_cabinet_path
    assert_text "Avatar saved"
    assert_selector ".ws-account-avatar-frame img.ws-account-avatar"
    blob = owner.reload.owner_avatars_attachments.order(id: :desc).first.blob
    assert_equal "image/jpeg", blob.content_type
    assert_equal "avatar-square.jpg", blob.filename.to_s

    square = page.evaluate_script("(() => { const el=document.querySelector('.ws-account-avatar-frame'); const b=el.getBoundingClientRect(); return [b.width, b.height] })()")
    assert_in_delta square[0], square[1], 1

    [390, 320].each do |width|
      page.driver.browser.manage.window.resize_to(width, 900)
      find("summary.ws-avatar-edit-trigger").click
      assert_selector ".ws-avatar-edit-panel", visible: true
      bounds = page.evaluate_script("({page: document.documentElement.scrollWidth, viewport: innerWidth})")
      assert_operator bounds["page"], :<=, bounds["viewport"] + 1
      find("summary.ws-avatar-edit-trigger").click
    end

    # The review DB can retain this attachment without its original disk file.
    # A missing avatar must show the branded fallback, without deleting the row.
    page.driver.browser.manage.window.resize_to(1400, 900)
    blob.service.delete(blob.key)
    visit owner_cabinet_path
    assert_selector ".ws-account-avatar[hidden]", visible: :all
    assert_selector ".ws-account-avatar-placeholder:not([hidden])", visible: true
    assert_selector ".ws-nav-avatar[hidden]", visible: :all
    assert_selector ".ws-nav-avatar-placeholder:not([hidden])", visible: true
    assert_equal 1, owner.reload.owner_avatars_attachments.count
  ensure
    page.driver.browser.manage.window.resize_to(1400, 900)
  end
end
