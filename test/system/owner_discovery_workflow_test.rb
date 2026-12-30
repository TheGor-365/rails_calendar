require "application_system_test_case"
require "tempfile"
require "base64"
require_relative "../support/owner_service_catalogue_test_data"

class OwnerDiscoveryWorkflowSystemTest < ApplicationSystemTestCase
  include OwnerServiceCatalogueTestData

  setup do
    use_desktop_viewport!
    @owner = make_test_owner("guided-profile-browser@example.test")
    @profile = @owner.create_owner_workspace!.create_professional_profile!
    @service = OwnerIntelligence::ProfessionalDiscovery.new(owner: @owner, profile: @profile)
    @service.append_round!(source_digest: @service.read.fetch("source_digest"), base_revision: 0, locale: "en", proposal: {
      "questions" => [
        { "text" => "Which photography assignments do you accept?", "options" => ["Product catalog photos", "Portrait sessions"], "multiple" => true, "source_ids" => [] },
        { "text" => "Where do you deliver photography assignments?", "options" => ["Studio", "Client location"], "multiple" => false, "source_ids" => [] }
      ]
    })
    visit sign_in_path
    fill_in "Email address", with: @owner.email
    fill_in "Password", with: OwnerServiceCatalogueTestData::PASSWORD
    click_button "Sign in"
    assert_current_path workspace_path
  end

  def append_legacy_adaptive_card!(criterion_id:, multiple:, text:, options:)
    current = @service.read
    payload = current.fetch("plan").deep_dup
    id = "Q-#{payload.fetch("next_id")}"
    card = {
      "id" => id, "criterion_id" => criterion_id, "attempt_key" => "f" * 64,
      "text" => text, "multiple" => multiple,
      "options" => options.each_with_index.map { |label, index| { "id" => "O-#{index + 1}", "label" => label } },
      "source_ids" => [], "answer_sources" => {}
    }
    payload.fetch("questions") << card
    payload["attempted_keys"] = (payload.fetch("attempted_keys") + [card.fetch("attempt_key")]).uniq
    payload["next_id"] = payload.fetch("next_id") + 1
    version = current.fetch("revision") + 1
    source_digest = current.fetch("source_digest")
    digest = GuidedDiscovery::Plan.digest([@profile.id, @owner.id, version, source_digest, payload])
    @profile.professional_discovery_revisions.create!(
      author: @owner, version: version, source_digest: source_digest, payload: payload, digest: digest
    )
    id
  end

  test "saved answer advances in the existing modal and keeps local step history" do
    visit owner_cabinet_path
    find("header[data-wa-banner='account'] a[data-wa-page-dialog][href='#{owner_practice_path}']").click
    within_frame(find("iframe[data-wa-embedded-page]")) do
      assert_selector "#owner-practice"
      find("a[data-wa-navigation-action='profile_fill']").click
      assert_selector "#wa-profile-discovery #contextual-decision-form"
      find("label.wa-choice-toggle", text: "Product catalog photos", exact_text: true).click
      assert_checked_field "Product catalog photos", visible: :all
      find("#contextual-decision-form button[type=submit]").click
      assert_selector "input[name=question_id][value='Q-2']", visible: :all
      assert_selector "[role=progressbar][aria-valuenow='1']"
    end
    assert_selector "dialog.wa-page-dialog[open]", count: 1
    assert_selector ".wa-page-dialog__trail button", count: 1
    within_frame(find("iframe[data-wa-embedded-page]")) do
      find("a[href*='question_id=Q-1']", match: :first).click
      assert_checked_field "Product catalog photos", visible: :all
      assert_selector "input[name=question_id][value='Q-1']", visible: :all
    end
    assert_selector ".wa-page-dialog__trail button", count: 1
    assert_equal 1, @service.read.dig("progress", "answered")
    assert_equal 0, @profile.ai_spend_entries.count
  end

  test "historical snapshot in existing modal stays read only and returns to current draft" do
    row = @service.save_answer!(source_digest: @service.read.fetch("source_digest"), base_revision: 1,
      question_id: "Q-1", selected: ["O-1"], note: "Private historical answer")
    visit owner_cabinet_path
    find("header[data-wa-banner='account'] a[data-wa-page-dialog][href='#{owner_practice_path}']").click
    within_frame(find("iframe[data-wa-embedded-page]")) do
      find("a[data-wa-navigation-action='profile_fill']").click
      assert_selector "#contextual-decision-form"
      assert_selector "header h1", text: "Profile completion", visible: :all
      find("a[href*='history=1']").click
      assert_selector "header h1", text: "Revision history", visible: :all
      find("a[data-discovery-history-revision='#{row.id}']").click
      assert_selector "#wa-discovery-historical-revision[data-revision-id='#{row.id}']"
      assert_text "Private historical answer"
      assert_no_selector "#wa-discovery-history form"
      find("#wa-discovery-history a[href='#{owner_practice_path(workflow: "profile_discovery")}']").click
      assert_selector "input[name=question_id][value='Q-2']", visible: :all
    end
    assert_selector "dialog.wa-page-dialog[open]", count: 1
    assert_equal 2, @service.read.fetch("revision")
  end

  test "adaptive transition opens branded confirmation, rejects cancel and stale form, and applies once" do
    source = @service.read.fetch("source_digest")
    @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    @service.save_answer!(source_digest: source, base_revision: 2, question_id: "Q-2", selected: ["O-1"], note: "")
    baseline = @service.read
    review = owner_practice_path(workflow: "profile_discovery", review: 1)
    button = "#adaptive-discovery-start-form button[name=confirmation][value='1']"
    dialog = "dialog.wa-confirm-dialog[open][data-wa-confirm-kind='overwrite']"
    approve = "#{dialog} [data-action='wa-page-dialog#confirmDiscard']"
    visit review
    find(button).click
    assert_selector dialog, count: 1
    assert_selector "#{dialog} h2", text: "Confirm changes"
    assert_selector "#{dialog} [data-wa-page-dialog-target='keepEditing']:focus"
    assert_selector "#{approve}.rc-action--primary", text: "Apply"
    find("#{dialog} [data-wa-page-dialog-target='keepEditing']").click
    assert_no_selector dialog
    assert_selector button
    assert_equal baseline.fetch("revision"), @service.read.fetch("revision")

    find(button).click
    assert_selector dialog
    page.execute_script("document.querySelector('#adaptive-discovery-start-form input[name=base_revision]').value = '999'")
    find(approve).click
    assert_no_selector dialog
    assert_selector button
    assert_equal baseline.fetch("revision"), @service.read.fetch("revision")
    assert_equal 0, @profile.ai_spend_entries.count

    page.current_window.resize_to(390, 844)
    visit review
    find(button).click
    assert_selector dialog
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
    find(approve).click
    assert_selector "#wa-discovery-quality"
    assert_no_selector "#adaptive-discovery-start-form"
    assert_no_selector "dialog.wa-confirm-dialog[open]"
    assert_selector ".rc-mobile-dock--owner", count: 1
    current = @service.read
    assert_equal baseline.fetch("revision") + 1, current.fetch("revision")
    assert_equal GuidedDiscovery::AdaptivePlan::VERSION, current.dig("plan", "version")
    assert_equal baseline.dig("plan", "answers"), current.dig("plan", "answers")
    assert_empty current.dig("plan", "reviews")
    assert_equal 0, @profile.ai_spend_entries.count
    visit owner_practice_path(workflow: "profile_discovery")
    assert_selector "#wa-discovery-quality"
    assert_equal current.fetch("revision"), @service.read.fetch("revision")
  end

  test "adaptive transition uses the existing profile modal without another workspace" do
    source = @service.read.fetch("source_digest")
    @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    @service.save_answer!(source_digest: source, base_revision: 2, question_id: "Q-2", selected: ["O-1"], note: "")
    baseline = @service.read
    visit owner_cabinet_path
    find("header[data-wa-banner='account'] a[data-wa-page-dialog][href='#{owner_practice_path}']").click
    within_frame(find("iframe[data-wa-embedded-page]")) do
      find("a[data-wa-navigation-action='profile_fill']").click
      find("#adaptive-discovery-start-form button[name=confirmation][value='1']").click
      assert_selector "dialog.wa-confirm-dialog[open][data-wa-confirm-kind='overwrite']", count: 1
      find("dialog.wa-confirm-dialog[open] [data-action='wa-page-dialog#confirmDiscard']").click
      assert_selector "#wa-discovery-quality"
      assert_no_selector "dialog.wa-confirm-dialog[open]"
    end
    assert_current_path owner_cabinet_path
    assert_selector "dialog.wa-page-dialog[open]", count: 1
    assert_equal baseline.fetch("revision") + 1, @service.read.fetch("revision")
    assert_equal baseline.dig("plan", "answers"), @service.read.dig("plan", "answers")
    assert_equal 0, @profile.ai_spend_entries.count
  end

  def assert_banner_path_geometry(width)
    assert_selector "header[data-wa-banner] .wa-banner__path > .wa-banner__path-label"
    assert page.evaluate_script(<<~JS), "banner icon remains left of the first text line at #{width}px"
      (() => {
        const path = document.querySelector("header[data-wa-banner] .wa-banner__path");
        const icon = path?.querySelector(":scope > .bi");
        const label = path?.querySelector(":scope > .wa-banner__path-label");
        if (!icon || !label) return false;
        const range = document.createRange();
        range.selectNodeContents(label);
        const firstLine = range.getClientRects()[0];
        const glyph = icon.getBoundingClientRect();
        if (!firstLine) return false;
        return getComputedStyle(path).flexWrap === "nowrap" &&
          getComputedStyle(icon).flexShrink === "0" &&
          glyph.width > 0 && firstLine.left >= glyph.right + 5 &&
          firstLine.bottom > glyph.top && firstLine.top < glyph.bottom &&
          label.getBoundingClientRect().right <= path.getBoundingClientRect().right + 1 &&
          path.scrollWidth <= path.clientWidth + 1 &&
          document.documentElement.scrollWidth <= window.innerWidth + 1;
      })()
    JS
  end

  test "mobile action rails keep all peer actions in one row with dominant icons and local overflow" do
    visit owner_practice_path(workflow: "profile_discovery")
    assert_selector "#contextual-decision-form"
    [320, 390, 400, 430].each do |width|
      page.current_window.resize_to(width, 844)
      assert_selector "header .wa-action-rail > a", count: 4
      result = page.evaluate_script(<<~JS)
        (() => {
          const rails = [...document.querySelectorAll("#owner-practice .wa-action-rail")];
          return rails.every(rail => {
            const actions = [...rail.querySelectorAll(".rc-action")];
            const rects = actions.map(a => a.getBoundingClientRect());
            const pair = rail.children.length === 2 && actions.length === 2;
            const filledPair = !pair || (Math.abs(rects[0].width - rects[1].width) < 2 &&
              Math.abs(rects[0].left - rail.getBoundingClientRect().left - parseFloat(getComputedStyle(rail).paddingLeft)) < 3 &&
              Math.abs(rail.getBoundingClientRect().right - rects[1].right - parseFloat(getComputedStyle(rail).paddingRight)) < 3);
            const questionNav = rail.classList.contains("wa-discovery-question-nav");
            const visibleStep = rail.querySelector(".ws-owner-tag")?.getClientRects().length;
            const fitsQuestionNav = !questionNav || (actions.length === 3 && !visibleStep &&
              rail.scrollWidth <= rail.clientWidth + 1 &&
              rects.every(r => r.left >= rail.getBoundingClientRect().left - 1 &&
                r.right <= rail.getBoundingClientRect().right + 1 && Math.abs(r.width - rects[0].width) < 2));
            return filledPair && fitsQuestionNav && getComputedStyle(rail).flexWrap === "nowrap" &&
              getComputedStyle(rail).overflowX === "auto" &&
              rects.every(r => Math.abs(r.top - rects[0].top) < 2 && r.height >= 44 && r.width >= 44) &&
              actions.every(a => {
                const icon = a.querySelector(".bi"), label = [...a.querySelectorAll(".rc-action-label")].find(l => l.getClientRects().length);
                return icon && label && parseFloat(getComputedStyle(icon).fontSize) > parseFloat(getComputedStyle(label).fontSize) &&
                  icon.getBoundingClientRect().bottom <= label.getBoundingClientRect().top + 1;
              });
          }) && document.documentElement.scrollWidth <= window.innerWidth + 1;
        })()
      JS
      assert result, "action rail geometry at #{width}px"
      assert_banner_path_geometry(width)
      assert_selector ".rc-mobile-dock--owner", count: 1
    end
    # A real focus target at the end of the narrow native scroll rail.
    page.current_window.resize_to(320, 844)
    assert page.evaluate_script(<<~JS)
      (() => {
        const rail = document.querySelector("header .wa-action-rail");
        const last = rail.querySelector("a:last-child");
        last.focus();
        const edge = rail.getBoundingClientRect(), item = last.getBoundingClientRect();
        return document.activeElement === last && item.right <= edge.right + 1 && item.left >= edge.left - 1;
      })()
    JS
    [768, 1280, 1440].each do |width|
      page.current_window.resize_to(width, 900)
      assert_selector "header .wa-action-rail > a", count: 4
      assert_banner_path_geometry(width)
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
    end
    assert_equal 1, @service.read.fetch("revision")
    assert_equal 0, @profile.ai_spend_entries.count
  end

  test "compact question navigation retains native boundaries and accessible names without writes" do
    page.current_window.resize_to(320, 844)
    visit owner_practice_path(workflow: "profile_discovery")
    within ".wa-discovery-question-nav" do
      assert_selector ".rc-action", count: 3
      assert_selector "button[disabled][aria-label='#{I18n.t("contextual_intake.previous_question")}']"
      assert_selector "a[aria-label='#{I18n.t("contextual_intake.review_decisions")}']"
      assert_selector ".rc-action-label--compact", count: 3
      assert_no_selector ".rc-action-label--full"
      find("a[href*='question_id=Q-2']").click
    end
    assert_selector "input[name=question_id][value='Q-2']", visible: :all
    within ".wa-discovery-question-nav" do
      assert_selector "button[disabled][aria-label='#{I18n.t("contextual_intake.next_question")}']"
      find("a[href*='question_id=Q-1']").click
    end
    assert_selector "input[name=question_id][value='Q-1']", visible: :all
    within ".wa-discovery-question-nav" do
      find("a[href*='review=1']").click
    end
    assert_current_path owner_practice_path(workflow: "profile_discovery", review: 1)
    assert_equal 1, @service.read.fetch("revision")
    assert_equal 0, @profile.ai_spend_entries.count
    assert_selector ".rc-mobile-dock--owner", count: 1
    %i[ru en hy es].each do |locale|
      %w[previous_question next_question review_decisions].each do |key|
        assert I18n.exists?("wa_profile_discovery.navigation.#{key}", locale), "#{locale}: #{key}"
      end
    end
  end

  test "native toggle and bulk actions stay local until explicit save" do
    page.current_window.resize_to(390, 844)
    visit owner_practice_path(workflow: "profile_discovery")
    assert_selector ".wa-choice-toggle", count: 2
    within "#contextual-decision-form" do
      find("label.wa-choice-toggle", text: "Product catalog photos", exact_text: true).click
      assert_checked_field "Product catalog photos", visible: :all
      assert_selector "button[data-wa-choice-group-target='bulk'][aria-pressed='mixed']"
      find("button[data-wa-choice-group-target='bulk']").click
      assert_checked_field "Product catalog photos", visible: :all
      assert_checked_field "Portrait sessions", visible: :all
      assert_selector "button[data-wa-choice-group-target='bulk'][aria-pressed='true']"
      find("label.wa-choice-special", text: "Not sure").click
      assert_no_checked_field "Product catalog photos", visible: :all
      assert_no_checked_field "Portrait sessions", visible: :all
      assert_checked_field "Not sure", visible: :all
      find("button[data-wa-choice-group-target='bulk']").click
      assert_checked_field "Product catalog photos", visible: :all
      assert_checked_field "Portrait sessions", visible: :all
      assert_no_checked_field "Not sure", visible: :all
      find("button[data-wa-choice-group-target='bulk']").click
      assert_no_checked_field "Product catalog photos", visible: :all
      assert_no_checked_field "Portrait sessions", visible: :all
      assert_selector "button[data-wa-choice-group-target='bulk'][aria-pressed='false']"
    end
    assert_equal 1, @service.read.fetch("revision")
    assert_equal 0, @profile.ai_spend_entries.count
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
    assert_selector ".rc-mobile-dock--owner", count: 1
  end

  test "adaptive discussion stays unresolved and survives explicit save and reopen" do
    source = @service.read.fetch("source_digest")
    row = @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.save_answer!(source_digest: source, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: source, base_revision: row.version, locale: "en", confirmation: true)
    binding = { source_digest: source, base_revision: row.version }
    target = @service.adaptive_context!(**binding).dig("projection", "planning", "targets").find { |item| item["criterion_id"] == "hard_skills:skill_inventory" }
    assert target
    row = @service.append_adaptive_round!(**binding, proposal: { "questions" => [
      { "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which skills do you use?", "options" => ["Photography", "Retouching"], "multiple" => true, "source_ids" => [] }
    ] })
    id = row.payload.fetch("questions").last.fetch("id")
    route = owner_practice_path(workflow: "profile_discovery", question_id: id)
    page.current_window.resize_to(390, 844)
    visit route
    within "#contextual-decision-form" do
      find("label.wa-choice-toggle", text: "Photography", exact_text: true).click
      assert_checked_field "Photography", visible: :all
      assert_selector "input[type='radio'][name='assessments[O-1]']:not([disabled])", visible: :all
      find("label.wa-choice-special", text: "Discuss with client", exact_text: true).click
      assert_checked_field "Discuss with client", visible: :all
      assert_no_checked_field "Photography", visible: :all
      assert_selector "input[type='radio'][name='assessments[O-1]'][disabled]", visible: :all
      find("button[data-wa-choice-group-target='bulk']").click
      assert_checked_field "Photography", visible: :all
      assert_checked_field "Retouching", visible: :all
      assert_no_checked_field "Discuss with client", visible: :all
      find("label.wa-choice-special", text: "Discuss with client", exact_text: true).click
      assert_checked_field "Discuss with client", visible: :all
      assert_no_checked_field "Retouching", visible: :all
      fill_in "note", with: "Agree scope first"
      assert_equal row.version, @service.read.fetch("revision")
      find("button[type=submit]").click
    end
    assert_current_path owner_practice_path(workflow: "profile_discovery")
    assert_equal row.version + 1, @service.read.fetch("revision")
    assert_equal ["discuss"], @service.read.dig("plan", "answers", id, "selected")
    refute @service.read.dig("plan", "answers", id).key?("assessment")
    assert_equal 0, @profile.ai_spend_entries.count
    visit route
    assert_checked_field "Discuss with client", visible: :all
    assert_field "note", with: "Agree scope first"
    assert_selector ".rc-mobile-dock--owner", count: 1
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
  end

  test "adaptive per-choice condition is saved explicitly and guarded on edit" do
    source = @service.read.fetch("source_digest")
    row = @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.save_answer!(source_digest: source, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: source, base_revision: row.version, locale: "en", confirmation: true)
    binding = { source_digest: source, base_revision: row.version }
    target = @service.adaptive_context!(**binding).dig("projection", "planning", "targets").find { |item| item["criterion_id"] == "hard_skills:skill_inventory" }
    assert target
    row = @service.append_adaptive_round!(**binding, proposal: { "questions" => [
      { "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which skills do you use?", "options" => ["Photography", "Retouching"], "multiple" => true, "source_ids" => [] }
    ] })
    id = row.payload.fetch("questions").last.fetch("id")
    route = owner_practice_path(workflow: "profile_discovery", question_id: id)
    page.current_window.resize_to(390, 844)
    visit route
    within "#contextual-decision-form" do
      find("label.wa-choice-toggle", text: "Photography", exact_text: true).click
      find("label.wa-choice-toggle", text: "Retouching", exact_text: true).click
      within(".wa-choice-toggle-group:has(#discovery-O-1)") do
        find("details summary", text: "Condition", exact_text: true).click
        assert_selector "details[open]"
        fill_in "discovery-condition-O-1", with: "If the client provides assets"
      end
      assert_equal row.version, @service.read.fetch("revision")
      find("button[type=submit]").click
    end
    assert_current_path owner_practice_path(workflow: "profile_discovery")
    assert_equal row.version + 1, @service.read.fetch("revision")
    assert_equal({ "O-1" => "If the client provides assets" }, @service.read.dig("plan", "answers", id, "conditions", "values"))
    visit route
    assert_checked_field "Photography", visible: :all
    assert_checked_field "Retouching", visible: :all
    assert_field "discovery-condition-O-1", with: "If the client provides assets"
    fill_in "discovery-condition-O-1", with: ""
    find("a[href*='question_id=Q-2']", match: :first).click
    assert_selector "dialog.wa-confirm-dialog[open]", count: 1
    find("dialog.wa-confirm-dialog[open] [data-wa-page-dialog-target='keepEditing']").click
    assert_no_selector "dialog.wa-confirm-dialog[open]"
    assert_field "discovery-condition-O-1", with: ""
    assert_equal row.version + 1, @service.read.fetch("revision")
    find("#contextual-decision-form button[type=submit]").click
    assert_current_path owner_practice_path(workflow: "profile_discovery")
    refute @service.read.dig("plan", "answers", id).key?("conditions")
    assert_equal row.version + 2, @service.read.fetch("revision")
    assert_equal 0, @profile.ai_spend_entries.count
    assert_selector ".rc-mobile-dock--owner", count: 1
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
  end

  test "mobile confidence is unset until chosen and saves without provider or dock changes" do
    source = @service.read.fetch("source_digest")
    row = @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.save_answer!(source_digest: source, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: source, base_revision: row.version, locale: "en", confirmation: true)
    binding = { source_digest: source, base_revision: row.version }
    target = @service.adaptive_context!(**binding).dig("projection", "planning", "targets").find { |item| item["criterion_id"] == "identity:professions" }
    assert target
    row = @service.append_adaptive_round!(**binding, proposal: { "questions" => [
      { "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which professions describe your work?", "options" => ["Photographer", "Retoucher"], "multiple" => true, "source_ids" => [] }
    ] })
    id = row.payload.fetch("questions").last.fetch("id")
    route = owner_practice_path(workflow: "profile_discovery", question_id: id)
    page.current_window.resize_to(390, 844)
    visit route
    within "#contextual-decision-form" do
      find("label.wa-choice-toggle", text: "Photographer", exact_text: true).click
      find("label.wa-choice-toggle", text: "Retoucher", exact_text: true).click
      assert_selector "input#discovery-assessment-O-1-unset[type='radio']:not([disabled])", visible: :all
      assert_checked_field "discovery-assessment-O-1-unset", visible: :all
      find("label[for='discovery-assessment-O-1-confident']").click
      assert_checked_field "discovery-assessment-O-1-confident", visible: :all
      assert_checked_field "discovery-assessment-O-2-unset", visible: :all
      assert_equal row.version, @service.read.fetch("revision")
      find("button[type=submit]").click
    end
    assert_current_path owner_practice_path(workflow: "profile_discovery")
    assert_equal row.version + 1, @service.read.fetch("revision")
    assert_equal({ "O-1" => "confident", "O-2" => nil }, @service.read.dig("plan", "answers", id, "assessment", "values"))
    visit route
    assert_checked_field "discovery-assessment-O-1-confident", visible: :all
    assert_checked_field "discovery-assessment-O-2-unset", visible: :all
    find("label[for='discovery-assessment-O-1-uncertain']").click
    assert_checked_field "discovery-assessment-O-1-uncertain", visible: :all
    find("a[href*='question_id=Q-2']", match: :first).click
    assert_selector "dialog.wa-confirm-dialog[open]", count: 1
    find("dialog.wa-confirm-dialog[open] [data-wa-page-dialog-target='keepEditing']").click
    assert_checked_field "discovery-assessment-O-1-uncertain", visible: :all
    assert_equal row.version + 1, @service.read.fetch("revision")
    find("#contextual-decision-form button[type=submit]").click
    assert_current_path owner_practice_path(workflow: "profile_discovery")
    assert_equal row.version + 2, @service.read.fetch("revision")
    assert_equal "uncertain", @service.read.dig("plan", "answers", id, "assessment", "values", "O-1")
    assert_equal 0, @profile.ai_spend_entries.count
    assert_selector ".rc-mobile-dock--owner", count: 1
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
  end

  test "direct mobile workflow retains one card and fits narrow width" do
    page.current_window.resize_to(390, 844)
    visit owner_practice_path(workflow: "profile_discovery")
    assert_selector "#contextual-decision-form", count: 1
    assert_selector "#wa-profile-discovery textarea[rows='1']"
    assert_selector ".rc-mobile-dock--owner", count: 1
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
    find("label.wa-choice-toggle", text: "Product catalog photos", exact_text: true).click
    assert_checked_field "Product catalog photos", visible: :all
    find("#contextual-decision-form button[type=submit]").click
    assert_selector "input[name=question_id][value='Q-2']", visible: :all
    assert_selector "[role=progressbar][aria-valuenow='1']"
  end

  test "adaptive next-action record fits desktop and narrow mobile and opens the correct quality criterion" do
    source = @service.read.fetch("source_digest")
    row = @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.save_answer!(source_digest: source, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: source, base_revision: row.version, locale: "en", confirmation: true)
    visit owner_practice_path(workflow: "profile_discovery")
    selector = "#wa-discovery-next-action[data-planning-state=next_action] a[data-next-criterion='identity:professions']"
    [1280, 390, 320].each do |width|
      page.current_window.resize_to(width, 844)
      assert_selector selector, count: 1
      assert page.evaluate_script(<<~JS), "next action geometry at #{width}px"
        (() => {
          const row = document.querySelector("#wa-discovery-next-action .wa-record-row");
          const title = row.querySelector(".wa-record-row__title");
          const rect = row.getBoundingClientRect();
          return row.scrollWidth <= row.clientWidth + 1 && title.scrollWidth <= title.clientWidth + 1 &&
            rect.height >= 44 && rect.left >= 0 && rect.right <= window.innerWidth + 1 &&
            document.documentElement.scrollWidth <= window.innerWidth + 1;
        })()
      JS
      assert_selector ".rc-mobile-dock--owner", count: 1 if width < 768
    end
    find(selector).click
    assert_selector "#wa-quality-drilldown [data-quality-criterion='identity:professions']"
    assert_no_selector "#wa-discovery-next-action"
    assert_equal row.version, @service.read.fetch("revision")
    assert_equal 0, @profile.ai_spend_entries.count
  end

  test "owner adds a genuine work directly from the private portfolio on mobile" do
    source = @service.read.fetch("source_digest")
    row = @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.save_answer!(source_digest: source, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: source, base_revision: row.version, locale: "en", confirmation: true)
    list = owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq")
    visit list
    page.current_window.resize_to(320, 844)
    assert_selector "[data-pf-inventory-status='missing']"
    find("#wa-pf-case-declaration summary").click
    within "#adaptive-case-declaration-form" do
      fill_in "case_declaration_label", with: "Studio lighting exercise"
      fill_in "case_declaration_case_problem", with: "Neutral reference photo"
      fill_in "case_declaration_contribution", with: "I arranged the lighting"
      fill_in "case_declaration_case_solution", with: "Diffused the light"
      fill_in "case_declaration_case_methods", with: "Light meter; Diffusion"
      assert_selector "label.wa-choice-toggle .wa-choice-toggle__track", visible: true
      find("label.wa-choice-toggle", text: /./).click
      assert_selector "input#case_declaration_attested:checked", visible: :all
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
      click_button "Save work"
    end
    assert_selector "[data-pf-case-draft]", text: /I arranged the lighting/
    id = GuidedDiscovery::AdaptivePlan.entity_identity("case", "Studio lighting exercise")
    assert_current_path owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq", case_detail_id: id)
    assert_equal row.version + 1, @service.read.fetch("revision")
    gaps = all("[data-pf-gap-actions] a[data-pf-draft-gap-page]").flat_map { |link| link["data-pf-draft-gap-criteria"].split }
    assert_equal %w[outcome evidence sharing_rights].map { |field| "portfolio:case:#{id}:#{field}" }.sort, gaps.sort
    assert_selector "[data-pf-case-methods] .ws-owner-skill-chip", count: 2
    visit list
    assert_selector "[data-pf-case-row]", text: /Studio lighting exercise/, count: 1
    assert_selector "[data-pf-inventory-status='missing']"
    find("#wa-pf-case-declaration summary").click
    [320, 400, 1280].each do |width|
      page.current_window.resize_to(width, 844)
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
    end
  end

  test "owner selects current case skill and service associations in the existing private detail" do
    source = @service.read.fetch("source_digest")
    row = @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.save_answer!(source_digest: source, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: source, base_revision: row.version, locale: "en", confirmation: true)
    row = @service.register_adaptive_entities!(source_digest: source, base_revision: row.version, confirmation: true,
      declarations: [{ "kind" => "case", "label" => "Studio portrait practice", "source_ids" => ["Q-1"] },
        { "kind" => "skill", "label" => "Studio lighting", "source_ids" => ["Q-2"] },
        { "kind" => "service", "label" => "Portrait sessions", "source_ids" => ["Q-1"] }])
    ids = row.payload.fetch("entities").to_h { |entity| [entity.fetch("kind"), entity.fetch("id")] }
    path = owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq", case_detail_id: ids.fetch("case"))
    visit path
    page.current_window.resize_to(320, 844)
    page.execute_script("document.querySelector('#wa-pf-case-associations summary').scrollIntoView({ block: 'center', behavior: 'instant' })")
    find("#wa-pf-case-associations summary").click
    within "#adaptive-case-associations-form" do
      check "Studio lighting"
      check "Portrait sessions"
      page.execute_script("document.querySelector('#adaptive-case-associations-form button[type=submit]').scrollIntoView({ block: 'center', behavior: 'instant' })")
      click_button "Save links"
    end
    assert_current_path path
    assert_selector "#wa-pf-case-associations[data-pf-association-state='self_reported']"
    assert_equal row.version + 1, @service.read.fetch("revision")
    visit owner_artifacts_path(kind: "portfolio_case")
    find("[data-portfolio-case-id='#{ids.fetch("case")}'] a").click
    assert_current_path path
    page.execute_script("document.querySelector('#wa-pf-case-associations summary').scrollIntoView({ block: 'center', behavior: 'instant' })")
    find("#wa-pf-case-associations summary").click
    within "#adaptive-case-associations-form" do
      assert_checked_field "Studio lighting"
      assert_checked_field "Portrait sessions"
    end
    [320, 400, 1280].each do |width|
      page.current_window.resize_to(width, 844)
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
      assert_selector ".rc-mobile-dock--owner", count: 1 if width < 768
    end
    assert_equal row.version + 1, @service.read.fetch("revision")
    assert_equal 0, @profile.ai_spend_entries.count
  end

  test "private portfolio case disclosure is compact and navigates to canonical quality without AI" do
    source = @service.read.fetch("source_digest")
    row = @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "Product photography practice, permission to share is denied")
    row = @service.save_answer!(source_digest: source, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "Personal lighting trial in the studio")
    row = @service.start_adaptive!(source_digest: source, base_revision: row.version, locale: "en", confirmation: true)
    row = @service.register_adaptive_entities!(source_digest: source, base_revision: row.version, confirmation: true,
      declarations: [{ "kind" => "case", "label" => "Restricted product catalogue photography practice", "source_ids" => ["Q-1"] },
        { "kind" => "case", "label" => "Personal studio lighting trial", "source_ids" => ["Q-2"] }])
    id = row.payload.fetch("entities").find { |entity| entity.fetch("label").start_with?("Restricted") }.fetch("id")
    candidates = [{ "criterion_id" => "portfolio:case:#{id}:sharing_rights", "proposed_state" => "excluded",
      "value" => nil, "reason" => "Permission to share is denied", "source_ids" => ["Q-1"] }]
    draft = @service.preview_evidence!(source_digest: source, base_revision: row.version, candidates: candidates).fetch("draft")
    row = @service.save_adaptive_review!(source_digest: source, base_revision: row.version, candidates: candidates,
      expected_digest: draft.fetch("digest"), decisions: draft.fetch("candidates").to_h { |candidate| [candidate.fetch("id"), "accept"] }, confirmation: true)
    visit owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq")
    card = "[data-pf-case-row='#{id}'][data-pf-case-state='private_only']"
    assert_selector card, text: "Restricted product catalogue photography practice"
    assert_no_selector "#{card} input[type=checkbox]"
    assert_selector "#adaptive-portfolio-faq-select-form input[name='case_ids[]']", count: 1, visible: :all
    within "#adaptive-portfolio-faq-select-form" do
      toggle = find("label.wa-choice-toggle", text: "Personal studio lighting trial")
      assert toggle.has_selector?(".wa-choice-toggle__track", visible: true)
      toggle.click
      assert_selector "input[name='case_ids[]']:checked", count: 1, visible: :all
      toggle.click
      assert_no_selector "input[name='case_ids[]']:checked", visible: :all
    end
    assert_no_selector "#{card} details[open]"
    assert_no_selector "#{card} [data-pf-fact]"
    [1280, 400, 320].each do |width|
      page.current_window.resize_to(width, 844)
      assert_selector "#{card} summary"
      assert page.evaluate_script(<<~JS), "private case disclosure fits at #{width}px"
        (() => {
          const card = document.querySelector(#{card.to_json});
          const summary = card.querySelector("summary");
          const rect = summary.getBoundingClientRect();
          return rect.height >= 44 && rect.left >= 0 && rect.right <= window.innerWidth + 1 &&
            card.scrollWidth <= card.clientWidth + 1 &&
            document.documentElement.scrollWidth <= window.innerWidth + 1;
        })()
      JS
      assert_selector ".rc-mobile-dock--owner", count: 1 if width < 768
    end
    find("#{card} summary").click
    assert_selector "#{card} details[open] [data-pf-fact='portfolio:case:#{id}:sharing_rights']", text: "Permission to share is denied"
    find("#{card} summary").click
    assert_no_selector "#{card} details[open]"
    find("#{card} summary").click
    assert_selector "#{card} details[open]"
    find("#{card} a[data-pf-case-quality='#{id}']").click
    assert_selector "#wa-quality-drilldown [data-quality-criterion='portfolio:case:#{id}:sharing_rights']"
    assert_equal row.version, @service.read.fetch("revision")
    assert_equal 0, @profile.ai_spend_entries.count
  end

  test "owner prepares a structured case card and sees only reviewed facts and separate evidence on mobile" do
    source = @service.read.fetch("source_digest")
    row = @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"],
      note: "Synthetic product photos: I arranged diffusion and shot a neutral test sample using a light meter.")
    row = @service.save_answer!(source_digest: source, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: source, base_revision: row.version, locale: "en", confirmation: true)
    row = @service.register_adaptive_entities!(source_digest: source, base_revision: row.version, confirmation: true,
      declarations: [{ "kind" => "case", "label" => "Studio product lighting sample", "source_ids" => ["Q-1"] }])
    id = row.payload.fetch("entities").sole.fetch("id")
    path = owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq", case_detail_id: id)
    visit path
    page.current_window.resize_to(320, 844)
    assert_no_selector "[data-pf-case-draft]"
    click_button "Prepare case draft"
    assert_selector "[data-pf-case-draft]"
    assert_selector "[data-pf-gap-actions] a[data-pf-draft-gap-page]", minimum: 1
    initial_actions = all("[data-pf-gap-actions] a[data-pf-draft-gap-page]")
    initial_pages = initial_actions.map { |link| link["data-pf-draft-gap-page"] }
    assert_equal initial_pages.uniq, initial_pages
    initial_criteria = initial_actions.flat_map { |link| link["data-pf-draft-gap-criteria"].split }
    assert_equal %w[case_problem contribution case_solution outcome case_methods evidence sharing_rights].map { |field| "portfolio:case:#{id}:#{field}" }.sort,
      initial_criteria.sort
    assert_equal row.version + 1, @service.read.fetch("revision")
    row = @profile.professional_discovery_revisions.order(:version).last
    candidates = {
      "case_problem" => "Neutral reference product photo",
      "contribution" => "I arranged the lighting",
      "case_solution" => "Diffused the light and measured exposure",
      "case_methods" => ["Light meter", "Diffusion"]
    }.map do |field, value|
      { "criterion_id" => "portfolio:case:#{id}:#{field}", "proposed_state" => "confirmed", "value" => value,
        "reason" => nil, "source_ids" => ["Q-1"] }
    end
    draft = @service.preview_evidence!(source_digest: source, base_revision: row.version, candidates: candidates).fetch("draft")
    row = @service.save_adaptive_review!(source_digest: source, base_revision: row.version, candidates: candidates,
      expected_digest: draft.fetch("digest"), decisions: draft.fetch("candidates").to_h { |candidate| [candidate.fetch("id"), "accept"] }, confirmation: true)
    visit path
    within "[data-pf-case-draft]" do
      assert_text "Neutral reference product photo"
      assert_text "I arranged the lighting"
      assert_text "Diffused the light and measured exposure"
      assert_selector "[data-pf-case-methods] .ws-owner-skill-chip", count: 2
      assert_selector "[data-pf-draft-evidence] [data-pf-fact]", count: 2
      assert_selector "[data-pf-gap-actions] a[data-pf-draft-gap-page]", minimum: 1
      actions = all("[data-pf-gap-actions] a[data-pf-draft-gap-page]")
      pages = actions.map { |link| link["data-pf-draft-gap-page"] }
      assert_equal pages.uniq, pages
      assert_equal %w[outcome evidence sharing_rights].map { |field| "portfolio:case:#{id}:#{field}" }.sort,
        actions.flat_map { |link| link["data-pf-draft-gap-criteria"].split }.sort
      assert_selector "[data-pf-draft-gap-criteria~='portfolio:case:#{id}:outcome']", text: "Outcome"
    end
    [320, 400, 1280].each do |width|
      page.current_window.resize_to(width, 844)
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
    end
    page.current_window.resize_to(320, 844)
    assert_selector ".rc-mobile-dock--owner", count: 1
    destinations = all("[data-pf-gap-actions] a[data-pf-draft-gap-page]").map do |link|
      [link["data-pf-draft-gap-page"], link["data-pf-draft-gap-criteria"].split]
    end
    destinations.each do |quality_page, criteria|
      find("[data-pf-gap-actions] a[data-pf-draft-gap-page='#{quality_page}']").click
      assert_selector "#wa-quality-drilldown"
      criteria.each { |criterion| assert_selector "#wa-quality-drilldown [data-quality-criterion='#{criterion}']" }
      visit path
    end
    click_link "Propose case draft with AI"
    assert_no_selector "#adaptive-case-draft-form"
    assert_current_path owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq", case_ids: [id])
    assert_selector "[data-pf-case-draft]", text: "Neutral reference product photo"
    assert_equal row.version, @service.read.fetch("revision")
    assert_equal 0, @profile.ai_spend_entries.count
  end

  test "owner opens a current case from the private library with native record filtering and responsive geometry" do
    source = @service.read.fetch("source_digest")
    row = @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.save_answer!(source_digest: source, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: source, base_revision: row.version, locale: "en", confirmation: true)
    id = @service.declare_adaptive_case!(source_digest: source, base_revision: row.version, confirmation: true,
      input: { "label" => "Fictional studio library record", "contribution" => "I arranged the fictional lighting" })
    revision = @service.read.fetch("revision")
    path = owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq", case_detail_id: id)
    visit owner_artifacts_path(kind: "portfolio_case")
    record = "[data-kind='portfolio_case'][data-portfolio-case-id='#{id}']"
    assert_selector "#{record} a.wa-record-row[href='#{path}']", text: "Fictional studio library record"
    assert_selector "#{record} .wa-record-row__state", text: "Private case"
    assert_no_text "I arranged the fictional lighting"
    fill_in "wa-library-search", with: "no-matching-synthetic-record"
    assert_no_selector record
    fill_in "wa-library-search", with: "studio library"
    assert_selector record
    [1440, 1280, 768, 430, 390, 320].each do |width|
      page.current_window.resize_to(width, 844)
      assert_selector "#{record} a.wa-record-row"
      assert page.evaluate_script(<<~JS), "library case record fits at #{width}px"
        (() => {
          const row = document.querySelector(#{record.to_json}).querySelector("a");
          const bounds = row.getBoundingClientRect();
          const icon = row.querySelector(".wa-record-row__icon").getBoundingClientRect();
          const title = row.querySelector(".wa-record-row__title").getBoundingClientRect();
          const meta = row.querySelector(".wa-record-row__meta").getBoundingClientRect();
          return bounds.height >= 44 && title.left - icon.right >= 8 &&
            meta.left >= bounds.left && meta.right <= bounds.right + 1 &&
            meta.top >= bounds.top && meta.bottom <= bounds.bottom + 1 &&
            document.documentElement.scrollWidth <= window.innerWidth + 1;
        })()
      JS
    end
    assert_selector ".rc-mobile-dock--owner", count: 1
    find("#{record} a.wa-record-row").click
    assert_selector "[data-pf-case-draft]", text: "I arranged the fictional lighting"
    assert_equal revision, @service.read.fetch("revision")
    assert_equal 0, @profile.ai_spend_entries.count
  end

  test "owner sees a verified private case image preview on the mobile case detail" do
    source = @service.read.fetch("source_digest")
    row = @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.save_answer!(source_digest: source, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: source, base_revision: row.version, locale: "en", confirmation: true)
    row = @service.register_adaptive_entities!(source_digest: source, base_revision: row.version, confirmation: true,
      declarations: [{ "kind" => "case", "label" => "Studio image preview browser sample", "source_ids" => ["Q-1"] }])
    id = row.payload.fetch("entities").sole.fetch("id")
    page.current_window.resize_to(320, 844)
    visit owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq", case_detail_id: id)

    png = Base64.strict_decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScL/nwAAAABJRU5ErkJggg==")
    Tempfile.create(["private-case-preview", ".png"]) do |file|
      file.binmode
      file.write(png)
      file.flush
      attach_file "Choose file", file.path
      check "I have permission to store this file in my private profile."
      find("#adaptive-case-artifact-form button[name=confirmation]").click
      assert_selector "#wa-pf-case-artifact[data-pf-artifact-state='attached']"
      preview = "[data-pf-artifact-preview] img[src*='/preview'][alt='Case image preview']"
      # The actual preview is lazy-loaded: visibility alone does not mean
      # the browser has received and decoded the raster bytes.
      page.execute_script("document.querySelector(arguments[0]).scrollIntoView({ block: 'center', behavior: 'instant' })", preview)
      assert_selector(preview, wait: 10) do |image|
        image.evaluate_script("this.complete && this.naturalWidth > 0 && this.naturalHeight > 0")
      end
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
      assert_selector ".rc-mobile-dock--owner", count: 1
      assert_equal 0, @profile.ai_spend_entries.count
    end
  end

  test "owner attaches and revokes a private work file on the mobile case detail" do
    source = @service.read.fetch("source_digest")
    row = @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.save_answer!(source_digest: source, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: source, base_revision: row.version, locale: "en", confirmation: true)
    row = @service.register_adaptive_entities!(source_digest: source, base_revision: row.version, confirmation: true,
      declarations: [{ "kind" => "case", "label" => "Studio product lighting sample", "source_ids" => ["Q-1"] }])
    id = row.payload.fetch("entities").sole.fetch("id")
    candidates = [{ "criterion_id" => "portfolio:case:#{id}:sharing_rights", "proposed_state" => "confirmed",
      "value" => "Owner-created sample; limited private review allowed", "reason" => nil, "source_ids" => ["Q-1"] }]
    draft = @service.preview_evidence!(source_digest: source, base_revision: row.version, candidates: candidates).fetch("draft")
    row = @service.save_adaptive_review!(source_digest: source, base_revision: row.version, candidates: candidates,
      expected_digest: draft.fetch("digest"), decisions: { draft.fetch("candidates").sole.fetch("id") => "accept" }, confirmation: true)
    page.current_window.resize_to(320, 844)
    criterion = "portfolio:case:#{id}:evidence"
    checks = @service.adaptive_context!(source_digest: source, base_revision: row.version).dig("projection", "quality", "checks")
      .select { |check| check.fetch("rubric") == "portfolio" }
    quality_page = checks.index { |check| check.fetch("id") == criterion } / OwnerSetupController::DISCOVERY_QUALITY_PAGE_SIZE + 1
    visit owner_practice_path(workflow: "profile_discovery", quality_rubric: "portfolio", quality_page: quality_page)
    find("[data-quality-criterion='#{criterion}'] summary").click
    quality_task = find("[data-quality-criterion='#{criterion}'] a[data-pf-evidence-task-action='upload']")
    task_id = quality_task["data-pf-evidence-task"]
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
    quality_task.click
    assert_selector "#wa-pf-case-artifact[data-pf-artifact-state='missing']"
    task = find("a[data-pf-evidence-task-action='upload'][href='#adaptive-case-artifact-form']")
    assert_equal task_id, task["data-pf-evidence-task"]
    task.click
    assert_selector "#adaptive-case-artifact-form"
    assert_equal row.version, @service.read.fetch("revision")
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
    Tempfile.create(["synthetic-lighting", ".txt"]) do |file|
      file.write("Fictional product photography test, no customer details.\n")
      file.flush
      attach_file "Choose file", file.path
      check "I have permission to store this file in my private profile."
      find("#adaptive-case-artifact-form button[name=confirmation]").click
      assert_selector "#wa-pf-case-artifact[data-pf-artifact-state='attached']"
      assert_link "Download file"
      assert_text "Evidence has not been reviewed."
      assert_selector "a[data-pf-evidence-task='#{task_id}'][data-pf-evidence-task-action='review'][href='#adaptive-case-artifact-review']", count: 1
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
      assert_selector ".rc-mobile-dock--owner", count: 1
      check "I have inspected this file, it supports this case, and I have the right to use it as private evidence."
      find("#adaptive-case-artifact-review button[name=confirmation]").click
      assert_selector "#wa-pf-case-artifact[data-pf-artifact-review='reviewed']"
      assert_no_selector "[data-pf-evidence-task]"
      assert_text "Owner-reviewed private case evidence."
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
      find("[data-pf-ai-grant] summary").click
      fill_in "Exact file excerpt", with: "Fictional product photography test"
      check "I have checked this excerpt and authorize sending it to xAI for selecting this case. It contains no confidential data."
      click_button "Authorize excerpt"
      assert_selector "[data-pf-ai-grant='authorized']"
      find("[data-pf-ai-grant] summary").click
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
      click_link "Use excerpt with AI"
      assert_selector "[data-pf-selected-excerpt]", text: "Fictional product photography test"
      assert_no_text "no customer details"
      visit owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq", case_detail_id: id)
      find("[data-pf-ai-grant] summary").click
      click_button "Withdraw AI permission"
      assert_selector "[data-pf-ai-grant='none']"
      click_button "Withdraw evidence review"
      assert_selector "#wa-pf-case-artifact[data-pf-artifact-review='unreviewed']"
      assert_selector "a[data-pf-evidence-task='#{task_id}'][data-pf-evidence-task-action='review']", count: 1
      find("#adaptive-case-artifact-remove button[name=confirmation]").click
      assert_selector "#wa-pf-case-artifact[data-pf-artifact-state='missing']"
      assert_selector "a[data-pf-evidence-task='#{task_id}'][data-pf-evidence-task-action='upload']", count: 1
      assert_no_link "Download file"
    end
    assert_equal row.version + 6, @service.read.fetch("revision")
    assert_equal 0, @profile.ai_spend_entries.count
  end

  test "owner can save and remove unverified case link in the existing mobile workflow" do
    source = @service.read.fetch("source_digest")
    row = @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.save_answer!(source_digest: source, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: source, base_revision: row.version, locale: "en", confirmation: true)
    row = @service.register_adaptive_entities!(source_digest: source, base_revision: row.version, confirmation: true,
      declarations: [{ "kind" => "case", "label" => "Studio product lighting sample", "source_ids" => ["Q-1"] }])
    id = row.payload.fetch("entities").sole.fetch("id")
    visit owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq")
    page.current_window.resize_to(320, 844)
    find("[data-pf-case-row='#{id}'] summary").click
    find("a[data-pf-case-source='#{id}']").click
    assert_selector "#wa-pf-case-source[data-pf-source-state='missing']"
    assert_selector "#adaptive-case-source-form"
    url = "https://example.com/studio-lighting-practice"
    fill_in "Source link", with: url
    find("#adaptive-case-source-form button[name=confirmation]").click
    assert_selector "#wa-pf-case-source[data-pf-source-state='self_reported']"
    assert_field "Source link", with: url
    assert_selector "a[href='#{url}'][target='_blank']"
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
    assert_selector ".rc-mobile-dock--owner", count: 1
    assert_equal row.version + 1, @service.read.fetch("revision")
    fill_in "Source link", with: ""
    find("#adaptive-case-source-form button[name=confirmation]").click
    assert_selector "#wa-pf-case-source[data-pf-source-state='missing']"
    assert_field "Source link", with: ""
    assert_equal row.version + 2, @service.read.fetch("revision")
    assert_equal 0, @profile.ai_spend_entries.count
  end

  test "paid question footer fits one row and disclosure and cancel are free" do
    source = @service.read.fetch("source_digest")
    row = @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.save_answer!(source_digest: source, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: source, base_revision: row.version, locale: "en", confirmation: true)
    info = "#wa-discovery-generation-info"
    rail = "#wa-discovery-footer-actions"
    button = "#profile-discovery-generate-form button[name=paid_consent]"
    OwnerIntelligence::DiscoveryGeneration.stub(:enabled?, true) do
      visit owner_practice_path(workflow: "profile_discovery")
      assert_selector "#{rail} > form#profile-discovery-generate-form"
      assert_selector "#{rail} > a", count: 2
      assert_selector "#{info}:not([open]) summary"
      assert_no_selector "#{info} p"
      [1440, 1280, 768, 430, 400, 390, 320].each do |width|
        page.current_window.resize_to(width, 844)
        assert_selector button
        geometry = page.evaluate_script(<<~JS)
          (() => {
            const rail = document.querySelector("#wa-discovery-footer-actions");
            const actions = [...rail.querySelectorAll(".rc-action")];
            const rects = actions.map(action => action.getBoundingClientRect());
            const bounds = rail.getBoundingClientRect();
            const mobile = matchMedia("(max-width: 767.98px)").matches;
            const pass = rects.length === 3 &&
              rects.every(r => r.height >= 44 && r.width >= 44 &&
                Math.abs(r.top - rects[0].top) <= 1 && Math.abs(r.height - rects[0].height) <= 1 &&
                Math.abs(r.width - rects[0].width) <= 1 &&
                r.left >= bounds.left && r.right <= bounds.right + 1) &&
              actions.every(action => action.scrollWidth <= action.clientWidth + 1 &&
                (!mobile || getComputedStyle(action).flexDirection === "column")) &&
              document.documentElement.scrollWidth <= window.innerWidth + 1;
            return { pass, mobile, viewport: window.innerWidth, documentWidth: document.documentElement.scrollWidth,
              bounds: { left: bounds.left, width: bounds.width },
              actions: actions.map((action, i) => ({ top: rects[i].top, left: rects[i].left,
                height: rects[i].height, width: rects[i].width, scrollWidth: action.scrollWidth,
                clientWidth: action.clientWidth, minHeight: getComputedStyle(action).minHeight,
                direction: getComputedStyle(action).flexDirection })) };
          })()
        JS
        assert geometry.fetch("pass"), "three peer actions fit at #{width}px: #{geometry.inspect}"
        assert_selector ".rc-mobile-dock--owner", count: 1 if width < 768
      end

      find("#{info} summary").click
      assert_selector "#{info}[open] p", text: I18n.t("wa_profile_discovery.generation_consent")
      find("#{info} summary").click
      assert_no_selector "#{info}[open]"
      assert_no_selector "#{info} p"
      begin
        page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [
          { name: "prefers-reduced-motion", value: "reduce" }
        ])
        find("#{info} summary").send_keys(:space)
        assert_selector "#{info}[open] p"
        find("#{info} summary").send_keys(:space)
        assert_no_selector "#{info}[open]"
      ensure
        page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [])
      end

      find(button).click
      dialog = "dialog.wa-confirm-dialog[open][data-wa-confirm-kind='paid']"
      assert_selector dialog, text: I18n.t("wa_profile_discovery.generation_consent")
      find("#{dialog} [data-wa-page-dialog-target='keepEditing']").click
      assert_no_selector dialog
      assert_selector button
      assert_equal row.version, @service.read.fetch("revision")
      assert_equal 0, @profile.ai_spend_entries.count
    end
  end

  test "typed service capability refs render as multi-select and preserve per-choice state" do
    source = @service.read.fetch("source_digest")
    row = @service.save_answer!(source_digest: source, base_revision: 1,
      question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.save_answer!(source_digest: source, base_revision: row.version,
      question_id: "Q-2", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: source, base_revision: row.version,
      locale: "en", confirmation: true)
    service_id = "E-#{'d' * 64}"
    criterion = "services:service:#{service_id}:capability_refs"
    id = append_legacy_adaptive_card!(criterion_id: criterion, multiple: false,
      text: "Which capabilities belong to this service?",
      options: ["Ruby on Rails + Vue.js/Capacitor", "Full cycle from design to deployment", "AI and API integration"])
    route = owner_practice_path(workflow: "profile_discovery", question_id: id)

    page.current_window.resize_to(1280, 900)
    visit route
    assert_selector "#wa-profile-discovery:not(.ws-owner-data-panel)"
    assert_selector ".wa-discovery-review-index"
    assert_selector "label.wa-contextual-note__label", text: I18n.t("contextual_intake.custom_or_note")
    assert_selector "label.wa-choice-toggle", count: 3
    assert_selector ".wa-choice-toggle__input[type='checkbox']", count: 3, visible: :all
    assert_no_selector ".wa-choice-toggle__input[type='radio']", visible: :all
    assert_selector "label.wa-choice-special", count: 4
    assert_selector ".wa-choice-special__input[type='checkbox']", count: 4, visible: :all
    assert_no_selector ".wa-choice-special__input[type='radio']", visible: :all
    assert_selector "button[data-wa-choice-group-target='bulk']:not([hidden])"
    assert_selector "input#discovery-assessment-O-1-unset:disabled", visible: :all
    within "#contextual-decision-form" do
      find("label.wa-choice-toggle", text: "Ruby on Rails + Vue.js/Capacitor", exact_text: true).click
      find("label.wa-choice-toggle", text: "Full cycle from design to deployment", exact_text: true).click
    end
    prompt_and_inline = page.evaluate_script(<<~JS)
      (() => {
        const prompt = document.querySelector(".wa-discovery-question-prompt");
        const firstChoice = document.querySelector(".wa-choice-toggle");
        const group = document.querySelector(".wa-choice-toggle-group:has(#discovery-O-1)");
        const assessment = group?.querySelector(".wa-choice-assessment")?.getBoundingClientRect();
        const condition = group?.querySelector(".wa-choice-condition")?.getBoundingClientRect();
        const submit = document.querySelector(".wa-discovery-submit")?.getBoundingClientRect();
        const fieldset = document.querySelector("#contextual-decision-form fieldset")?.getBoundingClientRect();
        if (!prompt || !firstChoice || !assessment || !condition || !submit || !fieldset) return false;
        const promptStyle = getComputedStyle(prompt);
        return promptStyle.borderTopWidth === "1px" &&
          firstChoice.getBoundingClientRect().top - prompt.getBoundingClientRect().bottom >= 12 &&
          Math.abs(assessment.top - condition.top) <= 2 &&
          Math.abs(submit.width - fieldset.width) <= 2;
      })()
    JS
    assert prompt_and_inline, "question has breathing room and a thin frame; assessment and condition share one row; submit fills the form"

    within(".wa-choice-toggle-group:has(#discovery-O-1)") do
      find("details summary", text: I18n.t("wa_profile_discovery.assessment.condition"), exact_text: true).click
      assert_selector "details[open] textarea"
      assert page.evaluate_script(<<~JS), "desktop condition editor reaches the row end"
        (() => {
          const inner = document.querySelector(".wa-choice-toggle-group:has(#discovery-O-1) .wa-choice-toggle__assessment-inner");
          const field = inner.querySelector("textarea").getBoundingClientRect();
          return Math.abs(inner.getBoundingClientRect().right - parseFloat(getComputedStyle(inner).paddingRight) - field.right) <= 3;
        })()
      JS
      find("details summary").click
    end
    [390, 320].each do |width|
      page.current_window.resize_to(width, 844)
      within(".wa-choice-toggle-group:has(#discovery-O-1)") do
        find("details summary").click
        assert_selector "details[open] textarea"
      end
      assert page.evaluate_script(<<~JS), "mobile metrics, custom label and condition fit at #{width}px"
        (() => {
          const inner = document.querySelector(".wa-choice-toggle-group:has(#discovery-O-1) .wa-choice-toggle__assessment-inner");
          const field = inner.querySelector("textarea").getBoundingClientRect();
          const style = getComputedStyle(inner);
          const custom = document.querySelector("label:has(#discovery-custom) .rc-action-label");
          const summary = document.querySelector("#wa-discovery-summary");
          const metrics = [...(summary?.querySelectorAll("[data-discovery-metric]") || [])];
          const rows = [...document.querySelectorAll("#wa-discovery-quality > .ws-owner-progress-top, #wa-profile-discovery > .ws-owner-progress-top")];
          return metrics.length === 3 && metrics.every(metric => metric.scrollWidth <= metric.clientWidth + 1 &&
            [...metric.children].every(el => el.scrollWidth <= el.clientWidth + 1)) &&
            rows.length >= 2 && rows.every(row => row.scrollWidth <= row.clientWidth + 1 &&
            [...row.children].every(el => getComputedStyle(el).whiteSpace === "nowrap" || el.tagName === "STRONG")) &&
            custom && getComputedStyle(custom).whiteSpace === "nowrap" &&
            custom.getBoundingClientRect().width <= custom.closest("label").clientWidth &&
            Math.abs(field.width - (inner.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight))) <= 3 &&
            document.documentElement.scrollWidth <= window.innerWidth + 1;
        })()
      JS
      within(".wa-choice-toggle-group:has(#discovery-O-1)") { find("details summary").click }
      assert_selector ".rc-mobile-dock--owner", count: 1
    end
    page.current_window.resize_to(1280, 900)

    # The selected icon is animated without a decorative accent outline.
    # Native radio keyboard navigation must still show an unclipped focus ring.
    find("label[for='discovery-assessment-O-1-high']").click
    assert_checked_field "discovery-assessment-O-1-high", visible: :all
    assert page.evaluate_script(<<~JS), "pointer selection has no external focus outline or accent border"
      (() => {
        const selected = document.querySelector("label[for='discovery-assessment-O-1-high']");
        const other = document.querySelector("label[for='discovery-assessment-O-1-medium']");
        const style = getComputedStyle(selected);
        const icon = getComputedStyle(selected.querySelector(".wa-choice-assessment__icon"));
        return style.outlineStyle === "none" &&
          style.borderColor === getComputedStyle(other).borderColor &&
          icon.transitionProperty.includes("transform");
      })()
    JS
    page.driver.browser.action.send_keys(:arrow_left).perform
    assert_checked_field "discovery-assessment-O-1-medium", visible: :all
    assert page.evaluate_script(<<~JS), "keyboard focus remains visible within the disclosure clip"
      (() => {
        const input = document.querySelector("#discovery-assessment-O-1-medium");
        const label = input.closest("label");
        const style = getComputedStyle(label);
        return document.activeElement === input && input.matches(":focus-visible") &&
          style.outlineStyle === "solid" && parseFloat(style.outlineWidth) >= 2 &&
          parseFloat(style.outlineOffset) <= -parseFloat(style.outlineWidth);
      })()
    JS
    # Emulate the real browser accessibility preference without changing the
    # user's choices or leaking this preference to another Selenium test.
    begin
      page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [
        { name: "prefers-reduced-motion", value: "reduce" }
      ])
      # CDP acknowledges the media override before Chromium necessarily
      # settles the preceding keyboard-driven transition. Observe the real
      # computed styles until the new preference is applied, with a bounded
      # deadline and per-property diagnostics (never relax the assertions).
      motion = page.evaluate_async_script(<<~JS)
        const done = arguments[arguments.length - 1];
        const deadline = performance.now() + 1000;
        const check = () => {
          const selected = document.querySelector("label[for='discovery-assessment-O-1-medium']");
          const other = document.querySelector("label[for='discovery-assessment-O-1-high']");
          const icon = selected.querySelector(".wa-choice-assessment__icon");
          const chevron = selected.closest(".wa-choice-toggle-group").querySelector(".wa-choice-condition > summary .bi-chevron-down");
          const state = {
            preference: matchMedia("(prefers-reduced-motion: reduce)").matches,
            transitions: [selected, icon, chevron].map(node => getComputedStyle(node).transitionProperty),
            transform: getComputedStyle(icon).transform,
            selectedFont: parseFloat(getComputedStyle(icon.querySelector(".bi")).fontSize),
            otherFont: parseFloat(getComputedStyle(other.querySelector(".wa-choice-assessment__icon .bi")).fontSize)
          };
          state.pass = state.preference && state.transitions.every(value => value === "none") &&
            state.transform === "none" && state.selectedFont > state.otherFont;
          if (state.pass || performance.now() >= deadline) { done(state); return; }
          setTimeout(check, 16);
        };
        setTimeout(check, 16);
      JS
      assert motion.fetch("pass"), "reduced-motion preference suppresses assessment and condition animation: #{motion.inspect}"
    ensure
      page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [])
    end
    assert_equal row.version + 1, @service.read.fetch("revision")
    find("label[for='discovery-assessment-O-1-unset']").click
    assert_checked_field "discovery-assessment-O-1-unset", visible: :all

    desktop_rail = page.evaluate_script(<<~JS)
      (() => {
        const rail = document.querySelector(".wa-choice-special-rail");
        const actions = [...rail.querySelectorAll(".wa-choice-special:not([hidden])")];
        const widths = actions.map(action => action.getBoundingClientRect().width);
        const styles = getComputedStyle(rail);
        const gaps = parseFloat(styles.columnGap || styles.gap || "0");
        const padding = parseFloat(styles.paddingLeft) + parseFloat(styles.paddingRight);
        const used = widths.reduce((sum, width) => sum + width, 0) + gaps * Math.max(0, widths.length - 1);
        return getComputedStyle(rail).overflowX === "visible" &&
          getComputedStyle(rail).flexWrap === "nowrap" &&
          actions.length >= 4 &&
          Math.max(...widths) - Math.min(...widths) <= 1 &&
          Math.abs(used - (rail.clientWidth - padding)) <= 4 &&
          actions.every(action => {
            const style = getComputedStyle(action);
            const icon = action.querySelector(".bi");
            const label = action.querySelector(".rc-action-label");
            return style.flexDirection === "column" && icon && label &&
              icon.getBoundingClientRect().bottom <= label.getBoundingClientRect().top + 1;
          });
      })()
    JS
    assert desktop_rail, "desktop special actions use one icon-above-caption rail"
    find(".wa-choice-special:not([hidden])", match: :first).hover
    assert page.evaluate_script(<<~JS)
      (() => {
        const rail = document.querySelector(".wa-choice-special-rail").getBoundingClientRect();
        const action = document.querySelector(".wa-choice-special:not([hidden])").getBoundingClientRect();
        return action.top >= rail.top - 1 && action.bottom <= rail.bottom + 1;
      })()
    JS
    label_weight = page.evaluate_script("parseInt(getComputedStyle(document.querySelector('.wa-contextual-note__label')).fontWeight, 10)")
    assert_operator label_weight, :<=, 500
    review_margin = page.evaluate_script("parseFloat(getComputedStyle(document.querySelector('.wa-discovery-review-index')).marginTop)")
    assert_operator review_margin, :>=, 24

    page.current_window.resize_to(320, 844)
    assert page.evaluate_script(<<~JS)
      (() => {
        const rail = document.querySelector(".wa-choice-special-rail");
        const style = getComputedStyle(rail);
        const actions = [...rail.querySelectorAll(".wa-choice-special:not([hidden])")];
        const widths = actions.map(action => action.getBoundingClientRect().width);
        return style.overflowX === "auto" &&
          parseFloat(style.paddingTop) >= 6 &&
          parseFloat(style.paddingBottom) >= 10 &&
          Math.max(...widths) - Math.min(...widths) <= 1 &&
          rail.scrollWidth > rail.clientWidth &&
          document.documentElement.scrollWidth <= window.innerWidth + 1;
      })()
    JS
    assert_selector ".rc-mobile-dock--owner", count: 1

    within "#contextual-decision-form" do
      assert_checked_field "Ruby on Rails + Vue.js/Capacitor", visible: :all
      assert_checked_field "Full cycle from design to deployment", visible: :all
      find("label[for='discovery-assessment-O-1-high']").click
      find("label[for='discovery-assessment-O-2-medium']").click
      assert_checked_field "discovery-assessment-O-1-high", visible: :all
      assert_checked_field "discovery-assessment-O-2-medium", visible: :all
      assert_selector ".wa-choice-assessment__label", text: I18n.t("wa_profile_discovery.assessment.applicability")
      assert_selector "input#discovery-assessment-O-1-high:not([disabled])", visible: :all
      assert_selector "input#discovery-assessment-O-2-medium:not([disabled])", visible: :all
      find("label.wa-choice-special", text: "Not sure", exact_text: true).click
      assert_no_checked_field "Ruby on Rails + Vue.js/Capacitor", visible: :all
      assert_no_checked_field "Full cycle from design to deployment", visible: :all
      find("label.wa-choice-toggle", text: "Ruby on Rails + Vue.js/Capacitor", exact_text: true).click
      find("label.wa-choice-toggle", text: "Full cycle from design to deployment", exact_text: true).click
      # Deselecting an option clears its assessment; a reselected option starts unset.
      # The owner explicitly chooses the levels again before saving.
      find("label[for='discovery-assessment-O-1-high']").click
      find("label[for='discovery-assessment-O-2-medium']").click
      within(".wa-choice-toggle-group:has(#discovery-O-1)") do
        find("details summary", text: I18n.t("wa_profile_discovery.assessment.condition"), exact_text: true).click
        fill_in "discovery-condition-O-1", with: "If the client provides assets"
      end
      within(".wa-choice-toggle-group:has(#discovery-O-2)") do
        find("details summary", text: I18n.t("wa_profile_discovery.assessment.condition"), exact_text: true).click
        fill_in "discovery-condition-O-2", with: "If the API access is available"
      end
      assert_equal row.version + 1, @service.read.fetch("revision")
      find("button[type=submit]").click
    end

    assert_no_text I18n.t("wa_profile_discovery.invalid_answer")
    assert_no_selector "#contextual-decision-form"
    saved = @service.read
    assert_equal row.version + 2, saved.fetch("revision")
    answer = saved.dig("plan", "answers", id)
    assert_equal %w[O-1 O-2], answer.fetch("selected")
    assert_equal "applicability", answer.dig("assessment", "dimension")
    assert_equal({ "O-1" => "high", "O-2" => "medium" }, answer.dig("assessment", "values"))
    assert_equal({ "O-1" => "If the client provides assets", "O-2" => "If the API access is available" },
      answer.dig("conditions", "values"))
    assert_equal false, saved.dig("plan", "questions").find { |card| card.fetch("id") == id }.fetch("multiple"),
      "editing must not rewrite the immutable historical card flag"
    assert_equal row.version + 2, saved.fetch("revision")
    assert_equal 0, @profile.ai_spend_entries.count

    visit route
    assert_checked_field "Ruby on Rails + Vue.js/Capacitor", visible: :all
    assert_checked_field "Full cycle from design to deployment", visible: :all
    assert_checked_field "discovery-assessment-O-1-high", visible: :all
    assert_checked_field "discovery-assessment-O-2-medium", visible: :all
    assert_field "discovery-condition-O-1", with: "If the client provides assets"
    assert_field "discovery-condition-O-2", with: "If the API access is available"
    assert_selector ".rc-mobile-dock--owner", count: 1
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
  end

end

