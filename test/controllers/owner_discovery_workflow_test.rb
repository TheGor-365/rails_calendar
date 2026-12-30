require "test_helper"
require "stringio"
require "base64"
require_relative "../support/owner_service_catalogue_test_data"

class OwnerDiscoveryWorkflowTest < ActionDispatch::IntegrationTest
  include OwnerServiceCatalogueTestData

  setup do
    @owner = make_test_owner("guided-owner@example.test")
    @profile = @owner.create_owner_workspace!.create_professional_profile!
    @service = OwnerIntelligence::ProfessionalDiscovery.new(owner: @owner, profile: @profile)
    @source = @service.read.fetch("source_digest")
    @service.append_round!(source_digest: @source, base_revision: 0, locale: "en", proposal: {
      "questions" => [
        { "text" => "Which work do you perform?", "options" => ["Portrait photography", "Product photography"], "multiple" => true, "source_ids" => [] },
        { "text" => "Where do you deliver?", "options" => ["Studio", "On location"], "multiple" => false, "source_ids" => [] }
      ]
    })
  end

  def login(user)
    post account_session_path, params: { email: user.email, password: OwnerServiceCatalogueTestData::PASSWORD }
    assert_response :redirect
  end

  def workflow(**args)
    owner_practice_path(workflow: "profile_discovery", **args)
  end

  def answer(**args)
    { source_digest: @source, base_revision: 1, question_id: "Q-1", option_ids: ["O-1"], note: "" }.merge(args)
  end

  test "discovery rail and semantic history heading are localized and read only" do
    login(@owner)
    %w[ru en hy es].each do |lang|
      post language_path, params: { locale: lang, return_to: workflow }
      assert_response :see_other
      assert_no_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
        get workflow
        assert_response :success
        assert_select "header .wa-action-rail", count: 1
        assert_select "header .wa-action-rail a[href='#{owner_capabilities_path}']", text: I18n.t("wa_profile_discovery.capabilities_action", locale: lang)
        assert_select "header h1", text: I18n.t("wa_profile_discovery.title", locale: lang)
        assert_select "#wa-profile-discovery .wa-action-rail:not(.wa-choice-special-rail)", count: 2
        assert_select "#wa-profile-discovery .wa-choice-special-rail", count: 1
        get workflow(history: 1)
        assert_response :success
        assert_select "header h1", text: I18n.t("wa_profile_discovery.history", locale: lang)
        assert_select "#wa-discovery-history .wa-action-rail"
      end
    end
  end

  test "empty discovery distinguishes provider off from paid gate off without a request" do
    empty_owner = make_test_owner("guided-empty-owner@example.test")
    empty_owner.create_owner_workspace!.create_professional_profile!
    login(empty_owner)
    assert_no_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
      Net::HTTP.stub(:start, ->(*) { flunk "Unexpected provider call" }) do
        OwnerIntelligence::DiscoveryGeneration.stub(:enabled?, false) do
          OwnerIntelligence::Grok.stub(:enabled?, false) do
            get workflow
            assert_select "#wa-profile-discovery [role=status]", text: I18n.t("wa_profile_discovery.provider_off", locale: :en), count: 0
            assert_select "#profile-discovery-generate-form", count: 0
          end
          OwnerIntelligence::Grok.stub(:enabled?, true) do
            get workflow
            assert_select "#wa-profile-discovery [role=status]", text: I18n.t("wa_profile_discovery.paid_generation_off", locale: :en), count: 0
            assert_select "#profile-discovery-generate-form", count: 0
          end
        end
      end
    end
  end

  test "one card, saved progress, previous answers and review are free" do
    login(@owner)
    assert_no_difference ["AiSpendEntry.count", "ProfessionalContextSnapshot.count", "OwnerInterviewAnswer.count"] do
      get workflow
      assert_response :success
      assert_select "#contextual-decision-form", count: 1
      assert_select "legend", text: "Which work do you perform?"
      assert_select "input[name='question_id'][value='Q-1']"
      assert_select "[role=progressbar][aria-valuenow='0'][aria-valuemax='2']"
      assert_difference "ProfessionalDiscoveryRevision.count", 1 do
        patch owner_discovery_answer_path, params: answer
        assert_redirected_to workflow
        assert_response :see_other
      end
      follow_redirect!
      assert_select "input[name='question_id'][value='Q-2']"
      assert_select "[role=progressbar][aria-valuenow='1']"
      get workflow(question_id: "Q-1")
      assert_select "input[value='O-1'][checked]"
      get workflow(review: 1)
      assert_select "#contextual-decision-form", count: 0
      assert_select ".wa-record-row", count: 2
    end
  end

  test "adaptive assessment controls save and reopen only selected valid values without AI" do
    login(@owner)
    row = @service.save_answer!(source_digest: @source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.save_answer!(source_digest: @source, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: @source, base_revision: row.version, locale: "en", confirmation: true)
    binding = { source_digest: @source, base_revision: row.version }
    target = @service.adaptive_context!(**binding).dig("projection", "planning", "targets").find { |item| item["criterion_id"] == "hard_skills:skill_inventory" }
    assert target
    row = @service.append_adaptive_round!(**binding, proposal: { "questions" => [
      { "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which skills do you use?", "options" => ["Photography", "Retouching"], "multiple" => true, "source_ids" => [] }
    ] })
    id = row.payload.fetch("questions").last.fetch("id")
    args = answer(base_revision: row.version, question_id: id, option_ids: %w[O-1 O-2], assessments: { "O-1" => "advanced", "O-2" => "" })
    assert_no_difference "AiSpendEntry.count" do
      get workflow(question_id: id)
      assert_response :success
      assert_select "input#discovery-assessment-O-1-unset[disabled]"
      assert_select ".wa-choice-toggle", count: 2
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        patch owner_discovery_answer_path, params: args.merge(assessments: { "O-1" => "high" })
        assert_response :unprocessable_entity
        patch owner_discovery_answer_path, params: args.merge(option_ids: ["O-1"], assessments: { "O-2" => "basic" })
        assert_response :unprocessable_entity
        [
          "advanced",
          { "O-1" => { "value" => "advanced" } },
          { "O-1" => ["advanced"] },
          { "O-1" => "a" * 33 },
          { "O-6" => "advanced" },
          (1..6).to_h { |number| ["O-#{number}", "basic"] }
        ].each do |malformed|
          patch owner_discovery_answer_path, params: args.merge(assessments: malformed)
          assert_response :unprocessable_entity
        end
      end
      assert_difference "ProfessionalDiscoveryRevision.count", 1 do
        patch owner_discovery_answer_path, params: args
        assert_redirected_to workflow
      end
      get workflow(question_id: id)
      assert_select "input[name='assessments[O-1]'][value='advanced'][checked]"
      assert_select "input[name='assessments[O-2]'][value=''][checked]"
      get workflow(review: 1)
      assert_select ".wa-record-row__title", text: /#{id} · Which skills do you use/
      assert_select ".wa-record-row__meta", text: /Photography · Advanced/
      current = @service.read.fetch("revision")
      condition_args = args.merge(base_revision: current, conditions: { "O-1" => "If assets are supplied" })
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        [
          "invalid",
          { "O-1" => { "value" => "nested" } },
          { "O-1" => ["nested"] },
          { "O-3" => "not selected" },
          { "O-1" => "x" * 201 }
        ].each do |invalid|
          patch owner_discovery_answer_path, params: condition_args.merge(conditions: invalid)
          assert_response :unprocessable_entity
        end
      end
      assert_difference "ProfessionalDiscoveryRevision.count", 1 do
        patch owner_discovery_answer_path, params: condition_args
        assert_redirected_to workflow
      end
      assert_equal "If assets are supplied", @service.read.dig("plan", "answers", id, "conditions", "values", "O-1")
      get workflow(question_id: id)
      assert_select "textarea[name='conditions[O-1]']:not([disabled])", text: "If assets are supplied"
      assert_select "input[name='assessments[O-1]'][value='advanced'][checked]"
      get workflow(review: 1)
      assert_select ".wa-record-row__meta", text: /Photography · Advanced · Conditional/
      assert_select ".wa-choice-saved-note", text: /If assets are supplied/
      historical = ProfessionalDiscoveryRevision.find_by!(professional_profile: @profile, version: current + 1)
      get workflow(revision_id: historical.id)
      assert_response :success
      assert_select "#wa-discovery-historical-revision", text: /If assets are supplied/
      assert_select "#wa-discovery-historical-revision", text: /Photography · Advanced · Conditional/
      current = @service.read.fetch("revision")
      discussion = args.except(:assessments).merge(base_revision: current, option_ids: ["discuss"], note: "Agree scope first")
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        patch owner_discovery_answer_path, params: discussion.merge(option_ids: %w[O-1 discuss])
        assert_response :unprocessable_entity
      end
      assert_difference "ProfessionalDiscoveryRevision.count", 1 do
        patch owner_discovery_answer_path, params: discussion
        assert_redirected_to workflow
      end
      assert_equal ["discuss"], @service.read.dig("plan", "answers", id, "selected")
      refute @service.read.dig("plan", "answers", id).key?("assessment")
      refute @service.read.dig("plan", "answers", id).key?("conditions")
      get workflow(question_id: id)
      assert_select "input[value=discuss][checked]"
      assert_select "input#discovery-assessment-O-1-unset[disabled]"
      assert_select "textarea", text: "Agree scope first"
      get workflow(review: 1)
      assert_select ".wa-record-row__meta", text: /Discuss with client/
    end
  end

  test "confidence fields are localized and survive explicit save and historical read" do
    login(@owner)
    row = @service.save_answer!(source_digest: @source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.save_answer!(source_digest: @source, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: @source, base_revision: row.version, locale: "en", confirmation: true)
    binding = { source_digest: @source, base_revision: row.version }
    target = @service.adaptive_context!(**binding).dig("projection", "planning", "targets").find { |item| item["criterion_id"] == "identity:professions" }
    assert target
    row = @service.append_adaptive_round!(**binding, proposal: { "questions" => [
      { "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which professions describe your work?", "options" => ["Photographer", "Retoucher"], "multiple" => true, "source_ids" => [] }
    ] })
    id = row.payload.fetch("questions").last.fetch("id")
    args = answer(base_revision: row.version, question_id: id, option_ids: %w[O-1 O-2], assessments: { "O-1" => "confident", "O-2" => "" })
    assert_no_difference "AiSpendEntry.count" do
      %w[ru en hy es].each do |lang|
        post language_path, params: { locale: lang, return_to: workflow }
        assert_response :see_other
        get workflow(question_id: id)
        assert_response :success
        assert_select ".wa-choice-assessment__label", text: I18n.t!("wa_profile_discovery.assessment.confidence", locale: lang)
        assert_select "label[for='discovery-assessment-O-1-confident']", text: I18n.t!("wa_profile_discovery.assessment.levels.confident", locale: lang)
        assert_select "input[name='assessments[O-1]'][value='confident'][disabled]"
        assert_select "input[name='assessments[O-1]'][value=''][disabled][checked]"
      end
      post language_path, params: { locale: "en", return_to: workflow }
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        patch owner_discovery_answer_path, params: args.merge(assessments: { "O-1" => "advanced" })
        assert_response :unprocessable_entity
        patch owner_discovery_answer_path, params: args.merge(option_ids: ["O-1"], assessments: { "O-2" => "confident" })
        assert_response :unprocessable_entity
      end
      assert_difference "ProfessionalDiscoveryRevision.count", 1 do
        patch owner_discovery_answer_path, params: args
        assert_redirected_to workflow
      end
      get workflow(question_id: id)
      assert_select "input[name='assessments[O-1]'][value='confident'][checked]"
      assert_select "input[name='assessments[O-2]'][value=''][checked]"
      get workflow(review: 1)
      assert_select ".wa-record-row__meta", text: /Photographer · Confident/
      historical = ProfessionalDiscoveryRevision.find_by!(professional_profile: @profile, version: row.version + 1)
      get workflow(revision_id: historical.id)
      assert_response :success
      assert_select "#wa-discovery-historical-revision", text: /Photographer · Confident/
      assert_select "#wa-discovery-history form", count: 0
    end
  end

  test "exact historical revision stays read only after source change and refresh" do
    login(@owner)
    historical = @service.save_answer!(source_digest: @source, base_revision: 1, question_id: "Q-1",
      selected: ["O-1"], note: "Historical private note")
    @profile.owner_interview_answers.create!(section_key: "A", selected_options: ["other"], notes: "Changed source")
    current = @service.read
    @service.refresh_stale!(source_digest: current.fetch("source_digest"), base_revision: current.fetch("revision"))
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
      get workflow(history: 1)
      assert_response :success
      assert_select "a[data-discovery-history-revision=?]", historical.id.to_s
      get workflow(revision_id: historical.id)
      assert_response :success
      assert_equal "private, no-store", response.headers["Cache-Control"]
      assert_select "#wa-discovery-historical-revision[data-revision-version='2']"
      assert_select "#wa-discovery-historical-revision p", text: "Historical private note"
      assert_select "#wa-discovery-history form", count: 0
      assert_select "#wa-discovery-history input", count: 0
      get workflow(revision_id: @profile.professional_discovery_revisions.first.id)
      assert_response :success
      assert_select "#wa-discovery-historical-revision p", text: "Historical private note", count: 0
      get workflow(revision_id: "invalid")
      assert_response :not_found
      get workflow(revision_id: 9_223_372_036_854_775_807)
      assert_response :not_found
    end
    delete sign_out_path
    foreign = make_test_owner("guided-history-foreign@example.test")
    login(foreign)
    get workflow(revision_id: historical.id)
    assert_response :not_found
    delete sign_out_path
    client = make_test_client("guided-history-client@example.test")
    login(client)
    get workflow(revision_id: historical.id)
    assert_redirected_to sign_in_path
  end

  test "generation endpoint is gated, free GET never calls and consent is submitter-only" do
    login(@owner)
    generation = OwnerIntelligence::DiscoveryGeneration
    @service.save_answer!(source_digest: @source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    @service.save_answer!(source_digest: @source, base_revision: 2, question_id: "Q-2", selected: ["O-1"], note: "")
    args = { source_digest: @source, base_revision: 3, discovery_locale: "en" }
    assert_no_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count", "IntakeAiQuota.sum(:call_count)"] do
      Net::HTTP.stub(:start, ->(*) { flunk "Unexpected provider call" }) do
        generation.stub(:enabled?, false) do
          get workflow
          assert_select "#profile-discovery-generate-form", count: 0
          assert_select "#wa-discovery-generation-info", count: 0
          assert_select "#wa-discovery-footer-actions > a", count: 2
          post generate_owner_discovery_path, params: args.merge(paid_consent: "1")
          assert_redirected_to workflow
        end
        generation.stub(:enabled?, true) do
          get workflow
          assert_select "#profile-discovery-generate-form button[name=paid_consent][value='1'][data-wa-confirm-kind=paid][data-turbo-confirm]"
          assert_select "#wa-discovery-footer-actions > form#profile-discovery-generate-form"
          assert_select "#wa-discovery-footer-actions > a", count: 2
          assert_select "#wa-discovery-generation-info:not([open]) summary .bi-info-circle"
          assert_select "#wa-discovery-generation-info [data-wa-accordion-target=content] p", text: I18n.t("wa_profile_discovery.generation_consent", locale: :en)
          assert_select "#profile-discovery-generate-form button[data-turbo-confirm=?]", I18n.t("wa_profile_discovery.generation_consent", locale: :en)
          assert_select "#profile-discovery-generate-form button[aria-describedby=wa-discovery-generation-info-label]"
          DevelopmentAiPolicy.stub(:uncapped?, true) do
            get workflow
            assert_response :success
            assert_select "#profile-discovery-generate-form button[name=paid_consent][value='1']:not([data-wa-confirm-kind]):not([data-turbo-confirm])"
            assert_select "#wa-discovery-generation-info:not([open]) #wa-discovery-generation-info-label", text: I18n.t("wa_profile_discovery.generation_info", locale: :en)
            assert_select "#profile-discovery-generate-form input[name=paid_consent]", count: 0
          end
          assert_select "#profile-discovery-generate-form input[name=paid_consent]", count: 0
          post generate_owner_discovery_path, params: args
          assert_response :unprocessable_entity
          post generate_owner_discovery_path, params: args.merge(paid_consent: "1", base_revision: 2)
          assert_redirected_to workflow
        end
      end
    end
  end

  test "paid generation footer keeps localized disclosure and complete confirmation without writes" do
    login(@owner)
    @service.save_answer!(source_digest: @source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    @service.save_answer!(source_digest: @source, base_revision: 2, question_id: "Q-2", selected: ["O-1"], note: "")
    assert_no_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count", "IntakeAiQuota.sum(:call_count)"] do
      Net::HTTP.stub(:start, ->(*) { flunk "Unexpected provider call" }) do
        OwnerIntelligence::DiscoveryGeneration.stub(:enabled?, true) do
          %w[ru en hy es].each do |lang|
            post language_path, params: { locale: lang, return_to: workflow }
            assert_response :see_other
            get workflow
            assert_response :success
            assert_select "#wa-discovery-generation-info:not([open]) #wa-discovery-generation-info-label", text: I18n.t("wa_profile_discovery.generation_info", locale: lang)
            assert_select "#wa-discovery-generation-info p", text: I18n.t("wa_profile_discovery.generation_consent", locale: lang)
            assert_select "#profile-discovery-generate-form button[aria-label=?][data-turbo-confirm=?]",
              I18n.t("wa_profile_discovery.generate", locale: lang), I18n.t("wa_profile_discovery.generation_consent", locale: lang)
            assert_select "#profile-discovery-generate-form .rc-action-label--compact", text: I18n.t("wa_profile_discovery.mobile_generate", locale: lang)
          end
        end
      end
    end
  end

  test "authorized generation uses mocked provider once and attaches current round" do
    login(@owner)
    @service.save_answer!(source_digest: @source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    @service.save_answer!(source_digest: @source, base_revision: 2, question_id: "Q-2", selected: ["O-1"], note: "")
    args = { source_digest: @source, base_revision: 3, discovery_locale: "en", paid_consent: "1" }
    proposal = { "questions" => [{ "text" => "What photography evidence can you share?", "options" => ["Portfolio", "References"],
      "multiple" => false, "source_ids" => ["Q-1"] }] }
    response = Struct.new(:code, :body).new("200", JSON.generate(status: "completed", id: "synthetic-discovery",
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(proposal) }] }],
      usage: { cost_in_usd_ticks: 100_000, input_tokens: 100, output_tokens: 50 }))
    http = Object.new
    http.define_singleton_method(:request) { |_req| response }
    calls = 0
    old_key = ENV["XAI_API_KEY"]
    ENV["XAI_API_KEY"] = "xai-synthetic-test-only-no-network-key"
    OwnerIntelligence::DiscoveryGeneration.stub(:enabled?, true) do
      Net::HTTP.stub(:start, ->(*_args, **_kwargs, &block) { calls += 1; block.call(http) }) do
        assert_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count"], 1 do
          post generate_owner_discovery_path, params: args
          assert_redirected_to workflow
          post generate_owner_discovery_path, params: args
          assert_redirected_to workflow
        end
      end
    end
    assert_equal 1, calls
    assert_equal "settled", @profile.ai_spend_entries.sole.status
    assert_equal "Q-3", @service.read.dig("progress", "next_question_id")
    assert_equal "draft", @profile.reload.onboarding_state
  ensure
    ENV["XAI_API_KEY"] = old_key
  end

  test "explicit stale refresh is free, history is preserved and replay denied" do
    login(@owner)
    @profile.owner_interview_answers.create!(section_key: "A", selected_options: ["other"], notes: "New source")
    stale = @service.read
    args = { source_digest: stale.fetch("source_digest"), base_revision: stale.fetch("revision") }
    assert_no_difference ["AiSpendEntry.count", "ProfessionalContextSnapshot.count"] do
      get workflow
      assert_select "form[action=?]", refresh_owner_discovery_path
      assert_select "#contextual-decision-form", count: 0
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        post refresh_owner_discovery_path, params: args
        assert_response :unprocessable_entity
      end
      assert_difference "ProfessionalDiscoveryRevision.count", 1 do
        post refresh_owner_discovery_path, params: args.merge(confirmation: "1")
        assert_redirected_to workflow
      end
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        post refresh_owner_discovery_path, params: args.merge(confirmation: "1")
        assert_redirected_to workflow
        post recover_owner_discovery_path, params: args.merge(discovery_locale: "en")
        assert_redirected_to workflow
      end
    end
    assert_equal 2, @service.read.fetch("revision")
    assert_empty @service.read.dig("plan", "questions")
    assert_equal 2, @profile.professional_discovery_revisions.first.payload.fetch("questions").size
  end

  test "invalid custom and stale or foreign requests do not change answers" do
    login(@owner)
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count"] do
      patch owner_discovery_answer_path, params: answer(option_ids: ["custom"])
      assert_response :unprocessable_entity
      assert_select "#contextual-decision-form[data-wa-invalid-draft='true']"
      patch owner_discovery_answer_path, params: answer(source_digest: "foreign")
      assert_redirected_to workflow
      delete sign_out_path
      client = make_test_client("guided-client@example.test")
      login(client)
      patch owner_discovery_answer_path, params: answer
      assert_redirected_to sign_in_path
      delete sign_out_path
      foreign = make_test_owner("guided-foreign@example.test")
      login(foreign)
      patch owner_discovery_answer_path, params: answer
      assert_redirected_to workflow
    end
    assert_empty @service.read.dig("plan", "answers")
  end

  test "explicit adaptive transition retains legacy answers and quality is server calculated and free" do
    login(@owner)
    saved = @service.save_answer!(**answer.except(:option_ids).merge(selected: ["O-1"]))
    args = { source_digest: @source, base_revision: saved.version, discovery_locale: "en" }
    assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalContextSnapshot.count"] do
      Net::HTTP.stub(:start, ->(*) { flunk "Unexpected provider call" }) do
        get workflow(review: 1)
        assert_select "#adaptive-discovery-start-form button[name=confirmation][value='1']"
        post start_adaptive_owner_discovery_path, params: args
        assert_response :unprocessable_entity
        assert_difference "ProfessionalDiscoveryRevision.count", 1 do
          post start_adaptive_owner_discovery_path, params: args.merge(confirmation: "1")
          assert_redirected_to workflow
        end
        current = @service.read
        assert_equal GuidedDiscovery::AdaptivePlan::VERSION, current.dig("plan", "version")
        assert_equal saved.payload.fetch("answers"), current.dig("plan", "answers")
        assert_empty current.dig("plan", "reviews")
        assert_no_difference "ProfessionalDiscoveryRevision.count" do
          post start_adaptive_owner_discovery_path, params: args.merge(confirmation: "1")
          assert_redirected_to workflow
          %w[en ru hy es].each do |lang|
            post language_path, params: { locale: lang, return_to: workflow }
            get workflow
            assert_response :success
            assert_select "#wa-discovery-quality progress[value='0.0'][max='100']"
            assert_select "[data-quality-rubric]", count: 10
            assert_select "#adaptive-discovery-start-form", count: 0
            assert_select "#contextual-decision-form", count: 1
            assert_select "input[name=question_id][value='Q-2']"
          end
        end
        patch owner_discovery_answer_path, params: answer(base_revision: current.fetch("revision"), question_id: "Q-2", option_ids: ["O-1"])
        assert_redirected_to workflow
        assert_equal 2, @service.read.dig("progress", "answered")
        assert_equal GuidedDiscovery::AdaptivePlan::VERSION, @service.read.dig("plan", "version")
        assert_equal saved.payload.fetch("answers"), saved.reload.payload.fetch("answers")
      end
    end
  end

  test "adaptive source revalidation is explicit and does not silently transfer answers" do
    login(@owner)
    saved = @service.save_answer!(**answer.except(:option_ids).merge(selected: ["O-1"]))
    row = @service.start_adaptive!(source_digest: @source, base_revision: saved.version, locale: "en", confirmation: true)
    @profile.owner_interview_answers.create!(section_key: "A", selected_options: ["other"], notes: "Changed source")
    state = @service.read
    binding = { source_digest: state.fetch("source_digest"), base_revision: row.version }
    preview = @service.preview_adaptive_revalidation!(**binding)
    assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
      Net::HTTP.stub(:start, ->(*) { flunk "Unexpected provider call" }) do
        get workflow
        assert_response :success
        assert_select "#adaptive-revalidation-form input[name=expected_digest][value=?]", preview.fetch("digest")
        assert_select "#adaptive-revalidation-form input[checked]", count: 0
        assert_select "#wa-discovery-quality", count: 0
        assert_no_difference "ProfessionalDiscoveryRevision.count" do
          post refresh_owner_discovery_path, params: binding.merge(confirmation: "1", expected_digest: "f" * 64)
          assert_redirected_to workflow
        end
        post refresh_owner_discovery_path, params: binding.merge(confirmation: "1", expected_digest: preview.fetch("digest"))
        assert_redirected_to workflow
        assert_empty @service.read.dig("plan", "answers")
        assert_equal saved.payload.fetch("answers"), row.reload.payload.fetch("answers")
      end
    end
  end

  test "client cannot activate adaptive discovery" do
    login(make_test_client("guided-adaptive-client@example.test"))
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count"] do
      post start_adaptive_owner_discovery_path, params: { source_digest: @source, base_revision: 1,
        discovery_locale: "en", confirmation: "1" }
      assert_redirected_to sign_in_path
    end
  end

  test "adaptive extraction HTTP review is free on GET and registers only explicitly accepted proposals" do
    owner = make_test_owner("guided-http-extraction@example.test")
    profile = owner.create_owner_workspace!.create_professional_profile!
    discovery = OwnerIntelligence::ProfessionalDiscovery.new(owner: owner, profile: profile)
    digest = discovery.read.fetch("source_digest")
    row = discovery.start_adaptive!(source_digest: digest, base_revision: 0, locale: "en", confirmation: true)
    packet = discovery.adaptive_provider_context!(source_digest: digest, base_revision: row.version)
    target = JSON.parse(packet.fetch("input")).fetch("targets").find { |item| item["criterion_id"] == "identity:professions" }
    row = discovery.append_adaptive_round!(source_digest: digest, base_revision: row.version, proposal: {
      "questions" => [{ "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which professions?", "multiple" => true, "options" => ["Photography", "Tailoring"], "source_ids" => [] }] })
    row = discovery.save_adaptive_answer!(source_digest: digest, base_revision: row.version, question_id: "Q-1", selected: ["O-1"], note: "")
    login(owner)
    path = workflow(review: 1, evidence_question_id: "Q-1")
    args = { source_digest: digest, base_revision: row.version, evidence_question_id: "Q-1" }
    proposal = { "candidates" => [], "entities" => [{ "kind" => "profession", "label" => "Photographer", "source_ids" => ["Q-1"] }],
      "source_dispositions" => [{ "source_id" => "Q-1", "disposition" => "facts_proposed",
        "reason" => "Supports the proposed profession.", "related_source_ids" => [] }] }
    provider_response = Struct.new(:code, :body).new("200", JSON.generate(status: "completed", id: "synthetic-http-extraction",
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(proposal) }] }],
      usage: { cost_in_usd_ticks: 100_000, input_tokens: 100, output_tokens: 50 }))
    http = Object.new
    http.define_singleton_method(:request) { |_req| provider_response }
    old_key = ENV["XAI_API_KEY"]
    ENV["XAI_API_KEY"] = "xai-synthetic-test-only-no-network-key"
    adapter = OwnerIntelligence::AdaptiveEvidenceExtraction
    adapter.stub(:enabled?, true) do
      Net::HTTP.stub(:start, ->(*) { flunk "GET must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count"] do
          get path
          assert_response :success
          assert_select "#adaptive-evidence-extract-form button[name=paid_consent][data-wa-confirm-kind=paid]"
          DevelopmentAiPolicy.stub(:uncapped?, true) do
            get path
            assert_response :success
            assert_select "#adaptive-evidence-extract-form button[name=paid_consent][value='1']:not([data-wa-confirm-kind]):not([data-turbo-confirm])"
            assert_select "#adaptive-evidence-extract-form input[name=paid_consent]", count: 0
          end
          post extract_owner_discovery_evidence_path, params: args
          assert_response :unprocessable_entity
        end
      end
      Net::HTTP.stub(:start, ->(*_args, **_kwargs, &block) { block.call(http) }) do
        assert_difference "AiSpendEntry.count", 1 do
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            post extract_owner_discovery_evidence_path, params: args.merge(paid_consent: "1")
            assert_redirected_to path
          end
        end
      end
    end
    adapter.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Recovery and review must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
          get path
          assert_response :success
          assert_select "#adaptive-evidence-apply-form fieldset[data-evidence-candidate]", count: 1
          assert_select "#adaptive-evidence-apply-form input[type=radio][checked]", count: 0
          assert_select "#adaptive-evidence-apply-form input[name=proposal]", count: 0
          preview = adapter.new(owner: owner, profile: profile).recover!(source_digest: digest, base_revision: row.version, question_ids: ["Q-1"])
          id = preview.fetch("entity_proposals").sole.fetch("id")
          source_disposition_id = preview.fetch("source_dispositions").sole.fetch("id")
          review = args.merge(expected_digest: preview.fetch("digest"), confirmation: "1",
            decisions: { id => "accept", source_disposition_id => "accept" })
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            post apply_owner_discovery_evidence_path, params: review.merge(decisions: { "forged" => "accept" })
            assert_response :unprocessable_entity
            post apply_owner_discovery_evidence_path, params: review.merge(decisions: { "P-#{'f' * 64}" => "accept" })
            assert_redirected_to path
            post apply_owner_discovery_evidence_path, params: review.merge(expected_digest: "f" * 64)
            assert_redirected_to path
          end
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            post apply_owner_discovery_evidence_path, params: review
            assert_redirected_to workflow(review: 1)
          end
          get workflow(review: 1)
          assert_response :success
          assert_select "#adaptive-evidence-extract-form", count: 0
          assert_select "#adaptive-evidence-apply-form", count: 0
          assert_equal "Photographer", discovery.read.dig("plan", "entities").sole.fetch("label")
          assert_empty row.reload.payload.fetch("entities")
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            post apply_owner_discovery_evidence_path, params: review
            assert_redirected_to workflow(review: 1)
          end
          delete sign_out_path
          login(make_test_client("guided-http-extraction-client@example.test"))
          post apply_owner_discovery_evidence_path, params: review
          assert_redirected_to sign_in_path
        end
      end
    end
  ensure
    ENV["XAI_API_KEY"] = old_key
  end

  test "invalid exact extraction renders safe reason and recorded cost without a paid GET or retry" do
    owner = make_test_owner("guided-http-invalid-evidence@example.test")
    profile = owner.create_owner_workspace!.create_professional_profile!
    discovery = OwnerIntelligence::ProfessionalDiscovery.new(owner: owner, profile: profile)
    digest = discovery.read.fetch("source_digest")
    row = discovery.start_adaptive!(source_digest: digest, base_revision: 0, locale: "en", confirmation: true)
    packet = discovery.adaptive_provider_context!(source_digest: digest, base_revision: row.version)
    target = JSON.parse(packet.fetch("input")).fetch("targets").find { |item| item["criterion_id"] == "identity:professions" }
    row = discovery.append_adaptive_round!(source_digest: digest, base_revision: row.version, proposal: {
      "questions" => [{ "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which professions?", "multiple" => true, "options" => ["Photography", "Tailoring"], "source_ids" => [] }] })
    row = discovery.save_adaptive_answer!(source_digest: digest, base_revision: row.version, question_id: "Q-1", selected: ["O-1"], note: "")
    adapter = OwnerIntelligence::AdaptiveEvidenceExtraction.new(owner: owner, profile: profile)
    prepared = adapter.send(:prepare, source_digest: digest, base_revision: row.version, question_ids: ["Q-1"])
    entry, = AiSpendLedger.reserve!(professional_profile: profile, operation: OwnerIntelligence::AdaptiveEvidenceExtraction::VERSION,
      model: OwnerIntelligence::Grok::MODEL, request_digest: prepared.fetch(:fingerprint))
    AiSpendLedger.settle!(entry: entry, response: { "id" => "fixture-not-for-display", "usage" => { "cost_in_usd_ticks" => 50_881_000 } },
      result: { "binding" => prepared.fetch(:binding), "outcome" => "invalid_result", "reason_code" => "entity_source_scope" })
    login(owner)
    Net::HTTP.stub(:start, ->(*) { flunk "No provider call for failed result" }) do
      assert_no_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count", "IntakeAiQuota.sum(:call_count)"] do
        get workflow(review: 1, evidence_question_id: "Q-1")
        assert_response :success
        assert_select "[data-evidence-status=invalid_result]"
        assert_select "[data-evidence-reason=entity_source_scope]"
        assert_includes response.body, "$0.00508810"
        refute_includes response.body, "fixture-not-for-display"
        assert_select "#adaptive-evidence-extract-form", count: 0
        assert_select "#adaptive-evidence-apply-form", count: 0
      end
    end
  end

  test "whole adaptive inventory HTTP preview and confirmation preserve explicit authority and cost" do
    owner = make_test_owner("guided-http-inventory@example.test")
    profile = owner.create_owner_workspace!.create_professional_profile!
    discovery = OwnerIntelligence::ProfessionalDiscovery.new(owner: owner, profile: profile)
    digest = discovery.read.fetch("source_digest")
    row = discovery.start_adaptive!(source_digest: digest, base_revision: 0, locale: "en", confirmation: true)
    packet = discovery.adaptive_provider_context!(source_digest: digest, base_revision: row.version)
    target = JSON.parse(packet.fetch("input")).fetch("targets").find { |item| item["criterion_id"] == "identity:professions" }
    row = discovery.append_adaptive_round!(source_digest: digest, base_revision: row.version, proposal: {
      "questions" => [{ "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which professions?", "multiple" => true, "options" => ["Photography", "Tailoring"], "source_ids" => [] }] })
    row = discovery.save_adaptive_answer!(source_digest: digest, base_revision: row.version, question_id: "Q-1", selected: %w[O-1 O-2], note: "")
    row = discovery.register_adaptive_entities!(source_digest: digest, base_revision: row.version,
      declarations: [{ "kind" => "profession", "label" => "Photographer", "source_ids" => ["Q-1"] },
        { "kind" => "profession", "label" => "Tailor", "source_ids" => ["Q-1"] }], confirmation: true)
    ids = row.payload.fetch("entities").map { |entity| entity.fetch("id") }
    path = workflow(review: 1, inventory_kind: "profession")
    login(owner)
    binding = { source_digest: digest, base_revision: row.version, kind: "profession", entity_ids: ids, question_ids: ["Q-1"] }
    preview = discovery.preview_adaptive_inventory!(**binding)
    args = { source_digest: digest, base_revision: row.version, inventory_kind: "profession",
      inventory_entity_ids: ids, inventory_question_ids: ["Q-1"], expected_digest: preview.fetch("digest"), confirmation: "1" }
    Net::HTTP.stub(:start, ->(*) { flunk "Inventory must not call provider" }) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
        assert_no_difference ["ProfessionalDiscoveryRevision.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
          get workflow(review: 1)
          assert_response :success
          assert_select "#wa-adaptive-inventory a[href='#{path}']"
          get path
          assert_response :success
          assert_select "#adaptive-inventory-preview-form input[type=checkbox][checked]", count: 0
          assert_select "[data-inventory-member]", count: 2
          assert_select "#adaptive-inventory-confirm-form", count: 0
          get workflow(review: 1, inventory_kind: "profession", inventory_preview: "1", inventory_question_ids: ["Q-999"])
          assert_response :success
          assert_select "#adaptive-inventory-confirm-form", count: 0
          get workflow(review: 1, inventory_kind: "profession", inventory_preview: "1", inventory_question_ids: ["Q-1"])
          assert_response :success
          assert_select "#adaptive-inventory-confirm-form input[name=expected_digest][value='#{preview.fetch("digest")}']"
          assert_select "#adaptive-inventory-confirm-form input[name='inventory_entity_ids[]']", count: 2
          assert_select "#adaptive-inventory-confirm-form button[name=confirmation][data-wa-confirm-kind=overwrite]"
          post confirm_owner_discovery_inventory_path, params: args.except(:confirmation)
          assert_response :unprocessable_entity
          post confirm_owner_discovery_inventory_path, params: args.merge(inventory_entity_ids: [ids.first])
          assert_redirected_to path
          post confirm_owner_discovery_inventory_path, params: args.merge(expected_digest: "f" * 64)
          assert_redirected_to path
          post confirm_owner_discovery_inventory_path, params: args.merge(inventory_question_ids: ["Q-999"])
          assert_redirected_to path
        end
        assert_difference ["ProfessionalDiscoveryRevision.count", "ActivityEvent.count", "DomainOutboxEvent.count"], 1 do
          post confirm_owner_discovery_inventory_path, params: args
          assert_redirected_to path
        end
        revision = discovery.read.fetch("revision")
        check = discovery.adaptive_context!(source_digest: digest, base_revision: revision).dig("projection", "quality", "checks")
          .find { |item| item.fetch("id") == "identity:professions" }
        assert_equal "satisfied", check.fetch("status")
        assert_empty row.reload.payload.fetch("reviews")
        assert_equal "draft", profile.reload.onboarding_state
        assert_no_difference ["ProfessionalDiscoveryRevision.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
          post confirm_owner_discovery_inventory_path, params: args
          assert_redirected_to path
          get path
          assert_response :success
          assert_select "#adaptive-inventory-confirm-form", count: 0
          delete sign_out_path
          login(@owner)
          post confirm_owner_discovery_inventory_path, params: args
          assert_redirected_to path
          get path
          assert_response :success
          assert_select "#adaptive-inventory-confirm-form", count: 0
          delete sign_out_path
          login(make_test_client("guided-http-inventory-client@example.test"))
          post confirm_owner_discovery_inventory_path, params: args
          assert_redirected_to sign_in_path
        end
      end
    end
  end

  test "batch extraction selects bounded saved answers, settles once and reviews each proposal for free" do
    owner = make_test_owner("guided-http-batch@example.test")
    profile = owner.create_owner_workspace!.create_professional_profile!
    discovery = OwnerIntelligence::ProfessionalDiscovery.new(owner: owner, profile: profile)
    digest = discovery.read.fetch("source_digest")
    row = discovery.start_adaptive!(source_digest: digest, base_revision: 0, locale: "en", confirmation: true)
    packet = discovery.adaptive_provider_context!(source_digest: digest, base_revision: row.version)
    target = JSON.parse(packet.fetch("input")).fetch("targets").find { |item| item["criterion_id"] == "identity:professions" }
    row = discovery.append_adaptive_round!(source_digest: digest, base_revision: row.version, proposal: {
      "questions" => [{ "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which professions?", "multiple" => true, "options" => ["Photography", "Tailoring"], "source_ids" => [] }] })
    row = discovery.save_adaptive_answer!(source_digest: digest, base_revision: row.version, question_id: "Q-1", selected: ["O-1"], note: "")
    packet = discovery.adaptive_provider_context!(source_digest: digest, base_revision: row.version)
    target = JSON.parse(packet.fetch("input")).fetch("targets").find { |item| item["criterion_id"] == "client_fit:exclusions" }
    row = discovery.append_adaptive_round!(source_digest: digest, base_revision: row.version, proposal: {
      "questions" => [{ "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which jobs are outside your scope?", "multiple" => false, "options" => ["Exclude events", "Consider events"], "source_ids" => [] }] })
    row = discovery.save_adaptive_answer!(source_digest: digest, base_revision: row.version, question_id: "Q-2", selected: ["O-1"], note: "")
    login(owner)
    ids = %w[Q-1 Q-2]
    path = workflow(review: 1, evidence_question_ids: ids)
    args = { source_digest: digest, base_revision: row.version, evidence_question_ids: ids.reverse }
    proposal = { "entities" => [{ "kind" => "profession", "label" => "Photographer", "source_ids" => ["Q-1"] }],
      "candidates" => [{ "criterion_id" => "client_fit:exclusions", "proposed_state" => "confirmed", "value" => "Exclude events", "reason" => nil, "source_ids" => ["Q-2"] }],
      "source_dispositions" => [
        { "source_id" => "Q-1", "disposition" => "facts_proposed", "reason" => "Supports the profession identity.", "related_source_ids" => [] },
        { "source_id" => "Q-2", "disposition" => "facts_proposed", "reason" => "Supports the work exclusion.", "related_source_ids" => [] }
      ] }
    response = Struct.new(:code, :body).new("200", JSON.generate(status: "completed", id: "synthetic-http-batch",
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(proposal) }] }],
      usage: { cost_in_usd_ticks: 100_000, input_tokens: 100, output_tokens: 50 }))
    requests = []
    http = Object.new
    http.define_singleton_method(:request) { |req| requests << JSON.parse(req.body); response }
    old_key = ENV["XAI_API_KEY"]
    ENV["XAI_API_KEY"] = "xai-synthetic-test-only-no-network-key"
    adapter = OwnerIntelligence::AdaptiveEvidenceExtraction
    adapter.stub(:enabled?, true) do
      Net::HTTP.stub(:start, ->(*) { flunk "Selection must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count"] do
          get workflow(review: 1)
          assert_response :success
          assert_select "#adaptive-evidence-select-form", count: 0
          assert_select "#adaptive-evidence-extract-form input[name='evidence_question_ids[]']", count: 2
          get workflow(review: 1, evidence_select: 1)
          assert_response :success
          assert_select "#adaptive-evidence-extract-form input[name='evidence_question_ids[]']", count: 2
          get path
          assert_response :success
          assert_select "[data-evidence-source]", count: 2
          assert_select "#adaptive-evidence-extract-form input[name='evidence_question_ids[]']", count: 2
          assert_select "#adaptive-evidence-extract-form button[name=paid_consent][data-wa-confirm-kind=paid]"
          get workflow(review: 1, evidence_question_ids: %w[Q-1 Q-999])
          assert_response :not_found
          post extract_owner_discovery_evidence_path, params: args
          assert_response :unprocessable_entity
          [%w[Q-1 Q-1], (1..7).map { |n| "Q-#{n}" }].each do |bad|
            post extract_owner_discovery_evidence_path, params: args.merge(evidence_question_ids: bad, paid_consent: "1")
            assert_response :unprocessable_entity
          end
          post extract_owner_discovery_evidence_path, params: args.merge(evidence_question_id: "Q-1", paid_consent: "1")
          assert_response :unprocessable_entity
        end
      end
      Net::HTTP.stub(:start, ->(*_args, **_kwargs, &block) { block.call(http) }) do
        assert_difference "AiSpendEntry.count", 1 do
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            post extract_owner_discovery_evidence_path, params: args.merge(paid_consent: "1")
            assert_redirected_to path
          end
        end
      end
    end
    assert_equal 1, requests.size
    assert_equal ids, JSON.parse(requests.sole.fetch("input").last.fetch("content")).fetch("answers").map { |item| item.dig("answer", "id") }
    adapter.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Recovery and review must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
          get path
          assert_response :success
          assert_select "#adaptive-evidence-apply-form input[name='evidence_question_ids[]']", count: 2
          assert_select "[data-evidence-provenance]", count: 2
          assert_select "#adaptive-evidence-apply-form input[type=radio][checked]", count: 0
          preview = adapter.new(owner: owner, profile: profile).recover!(source_digest: digest, base_revision: row.version, question_ids: ids)
          fact = preview.fetch("draft").fetch("candidates").sole.fetch("id")
          entity = preview.fetch("entity_proposals").sole.fetch("id")
          source_decisions = preview.fetch("source_dispositions").to_h { |item| [item.fetch("id"), "accept"] }
          review = args.merge(expected_digest: preview.fetch("digest"), confirmation: "1",
            decisions: { fact => "reject", entity => "accept" }.merge(source_decisions))
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            post apply_owner_discovery_evidence_path, params: review.merge(decisions: { entity => "accept" })
            assert_redirected_to path
          end
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            post apply_owner_discovery_evidence_path, params: review
            assert_redirected_to workflow(review: 1)
          end
          assert_equal "Photographer", discovery.read.dig("plan", "entities").sole.fetch("label")
          get workflow(quality_rubric: "identity")
          assert_response :success
          assert_select "[data-quality-related-question='Q-1']"
          assert_select "[data-quality-criterion]", count: 7
          assert_includes response.body, "Photographer"
          assert_empty row.reload.payload.fetch("entities")
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            post apply_owner_discovery_evidence_path, params: review
            assert_redirected_to workflow(review: 1)
            get path
            assert_response :success
            assert_select "#adaptive-evidence-extract-form", count: 0
            assert_select "#adaptive-evidence-apply-form", count: 0
            delete sign_out_path
            login(make_test_client("guided-http-batch-client@example.test"))
            post extract_owner_discovery_evidence_path, params: args.merge(paid_consent: "1")
            assert_redirected_to sign_in_path
          end
        end
      end
    end
  ensure
    ENV["XAI_API_KEY"] = old_key
  end

  test "quality drilldown is read only, current, localized and owner scoped" do
    login(@owner)
    get workflow(quality_rubric: "identity")
    assert_response :not_found
    row = @service.start_adaptive!(source_digest: @source, base_revision: 1, locale: "en", confirmation: true)
    quality = @service.adaptive_context!(source_digest: @source, base_revision: row.version).dig("projection", "quality")
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ActivityEvent.count", "DomainOutboxEvent.count"] do
      Net::HTTP.stub(:start, ->(*) { flunk "Quality drilldown must not call provider" }) do
        %w[ru en hy es].each do |lang|
          post language_path, params: { locale: lang, return_to: workflow }
          get workflow(quality_rubric: "identity")
          assert_response :success
          assert_select "#wa-quality-drilldown h3", text: I18n.t("wa_profile_discovery.adaptive.rubrics.identity", locale: lang)
          checks = quality.fetch("checks").select { |check| check.fetch("rubric") == "identity" }
          assert_select "[data-quality-criterion]", count: checks.size
          checks.each do |check|
            assert_select "[data-quality-criterion='#{check.fetch("id")}'][data-quality-status='#{check.fetch("status")}']"
          end
          assert_select "#contextual-decision-form", count: 0
          assert_select "#profile-discovery-generate-form", count: 0
          assert_select "#wa-quality-drilldown form", count: 0
          refute_includes response.body, "translation missing"
          GuidedDiscovery::Quality::RUBRICS.each_value do |fields|
            fields.each { |field| assert I18n.exists?("wa_profile_discovery.quality_details.fields.#{field}", lang) }
          end
          GuidedDiscovery::Quality::ENTITY_FIELDS.each_value do |_rubric, fields|
            fields.each { |field| assert I18n.exists?("wa_profile_discovery.quality_details.fields.#{field}", lang) }
          end
        end
        [{ quality_rubric: "foreign" }, { quality_rubric: ["identity"] }, { quality_page: "1" },
          { quality_rubric: "identity", quality_page: "0" }, { quality_rubric: "identity", quality_page: "2" },
          { quality_rubric: "identity", question_id: "Q-1" }, { quality_rubric: "identity", history: "1" }].each do |params|
          get workflow(**params)
          assert_response :not_found
        end
        delete sign_out_path
        login(make_test_client("guided-quality-client@example.test"))
        get workflow(quality_rubric: "identity")
        assert_redirected_to sign_in_path
      end
    end
  end

  test "adaptive discovery summary separates saved answers current pending review and confirmed quality" do
    login(@owner)
    row = @service.save_answer!(**answer.except(:option_ids).merge(selected: ["O-1"]))
    row = @service.start_adaptive!(source_digest: @source, base_revision: row.version, locale: "en", confirmation: true)
    get workflow
    assert_response :success
    assert_select "#wa-discovery-summary [data-discovery-metric=answers] strong", text: "1 / 2"
    assert_select "#wa-discovery-summary [data-discovery-metric=pending-reviews] strong", text: "0"
    row = @service.save_adaptive_answer!(source_digest: @source, base_revision: row.version, question_id: "Q-2",
      selected: ["O-1"], note: "Studio only; exclude on-location work")
    get workflow
    assert_select "#wa-discovery-summary [data-discovery-metric=answers] strong", text: "2 / 2"
    assert_equal 0.0, @service.adaptive_context!(source_digest: @source, base_revision: row.version).dig("projection", "quality", "quality_percent")
    assert_select "#wa-discovery-summary [data-discovery-metric=pending-reviews] strong", text: "0"

    candidates = [
      { "criterion_id" => "identity:activities", "proposed_state" => "confirmed", "value" => ["Portrait photography"], "reason" => nil, "source_ids" => ["Q-1"] },
      { "criterion_id" => "client_fit:exclusions", "proposed_state" => "confirmed", "value" => "On-location work", "reason" => nil, "source_ids" => ["Q-2"] }
    ]
    draft = @service.preview_evidence!(source_digest: @source, base_revision: row.version, candidates: candidates).fetch("draft")
    accepted = draft.fetch("candidates").find { |candidate| candidate.fetch("criterion_id") == "identity:activities" }
    row = @service.save_adaptive_review!(source_digest: @source, base_revision: row.version, candidates: candidates,
      expected_digest: draft.fetch("digest"), decisions: { accepted.fetch("id") => "accept" }, confirmation: true)
    version = row.version
    quality = @service.adaptive_context!(source_digest: @source, base_revision: version).dig("projection", "quality", "quality_percent")
    assert_operator quality, :>, 0

    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
      Net::HTTP.stub(:start, ->(*) { flunk "Summary GET must not call provider" }) do
        %w[ru en hy es].each do |lang|
          post language_path, params: { locale: lang, return_to: workflow }
          get workflow
          assert_response :success
          assert_select "#wa-discovery-summary [data-discovery-metric=answers] strong", text: "2 / 2"
          assert_select "#wa-discovery-summary [data-discovery-metric=pending-reviews] strong", text: "1"
          assert_select "#wa-discovery-summary [data-discovery-metric=quality] strong",
            text: ActionController::Base.helpers.number_to_percentage(quality, precision: 1, strip_insignificant_zeros: true)
          %w[title answers pending_reviews quality].each do |key|
            assert I18n.exists?("wa_profile_discovery.adaptive.summary.#{key}", lang)
          end
          refute_includes response.body, "translation missing"
        end
      end
    end

    original = row
    row = @service.save_adaptive_answer!(source_digest: @source, base_revision: version, question_id: "Q-2",
      selected: ["O-2"], note: "Now available on location")
    projection = @service.adaptive_context!(source_digest: @source, base_revision: row.version).fetch("projection")
    assert_equal "stale", projection.fetch("facts").find { |fact| fact.fetch("criterion_id") == "client_fit:exclusions" }.fetch("state")
    assert_equal quality, projection.dig("quality", "quality_percent")
    assert_equal 1, original.reload.payload.fetch("reviews").values.count { |review| review.fetch("decision") == "pending" }
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
      Net::HTTP.stub(:start, ->(*) { flunk "Summary GET must not call provider" }) do
        get workflow
        assert_response :success
        assert_select "#wa-discovery-summary [data-discovery-metric=answers] strong", text: "2 / 2"
        assert_select "#wa-discovery-summary [data-discovery-metric=pending-reviews] strong", text: "0"
      end
    end

    delete sign_out_path
    login(make_test_client("guided-summary-client@example.test"))
    get workflow
    assert_redirected_to sign_in_path
  end

  test "adaptive next action routes to the canonical criterion and pauses without repeating empty rounds" do
    login(@owner)
    row = @service.save_answer!(**answer.except(:option_ids).merge(selected: ["O-1"]))
    row = @service.start_adaptive!(source_digest: @source, base_revision: row.version, locale: "en", confirmation: true)
    get workflow
    assert_response :success
    assert_select "#contextual-decision-form", count: 1
    assert_select "#wa-discovery-next-action", count: 0
    row = @service.save_adaptive_answer!(source_digest: @source, base_revision: row.version,
      question_id: "Q-2", selected: ["O-1"], note: "Studio only; exclude on-location work")
    projection = @service.adaptive_context!(source_digest: @source, base_revision: row.version).fetch("projection")
    target = projection.dig("planning", "targets", 0)
    assert_equal "identity:professions", target.fetch("criterion_id")
    target_path = workflow(quality_rubric: target.fetch("rubric"), quality_page: 1)
    counts = ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ActivityEvent.count", "DomainOutboxEvent.count"]
    assert_no_difference counts do
      Net::HTTP.stub(:start, ->(*) { flunk "Planning GET must not call provider" }) do
        OwnerIntelligence::Grok.stub(:enabled?, false) do
          OwnerIntelligence::DiscoveryGeneration.stub(:enabled?, false) do
            %w[ru en hy es].each do |lang|
              post language_path, params: { locale: lang, return_to: workflow }
              get workflow
              assert_response :success
              assert_select "#wa-discovery-next-action[data-planning-state=next_action] a[data-next-criterion=?][data-next-action=?][href=?]",
                target.fetch("criterion_id"), target.fetch("action"), target_path
              assert_select "#wa-discovery-next-action .wa-record-row__title", text: "#{I18n.t("wa_profile_discovery.adaptive.next_step.actions.ask", locale: lang)} · #{I18n.t("wa_profile_discovery.quality_details.fields.professions", locale: lang)}"
              assert_select "#wa-discovery-next-action [role=status]", text: I18n.t("wa_profile_discovery.provider_off", locale: lang)
              assert_select "#profile-discovery-generate-form", count: 0
              get target_path
              assert_response :success
              assert_select "[data-quality-criterion=?]", target.fetch("criterion_id")
              assert_select "#wa-discovery-next-action", count: 0
              get workflow(question_id: "Q-1")
              assert_select "#contextual-decision-form", count: 1
              assert_select "#wa-discovery-next-action", count: 0
            end
          end
        end
      end
    end

    # Persist exact server-selected no-information batches through the same
    # append command used by settled empty provider output, never arbitrary keys.
    assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
      projection.fetch("quality").fetch("checks").size.times do
        break if projection.dig("planning", "state") == "paused_no_progress"
        assert_equal "next_action", projection.dig("planning", "state")
        row = @service.append_adaptive_round!(source_digest: @source, base_revision: row.version, proposal: { "questions" => [] })
        projection = @service.adaptive_context!(source_digest: @source, base_revision: row.version).fetch("projection")
      end
    end
    assert_equal "paused_no_progress", projection.dig("planning", "state")
    assert_operator projection.dig("planning", "remaining_gaps"), :>, 0
    refute projection.dig("quality", "data_complete")
    assert_equal 2, row.payload.fetch("answers").size
    assert_no_difference counts do
      Net::HTTP.stub(:start, ->(*) { flunk "Pause GET must not call provider" }) do
        %w[ru en hy es].each do |lang|
          post language_path, params: { locale: lang, return_to: workflow }
          get workflow
          assert_response :success
          assert_select "#wa-discovery-next-action[data-planning-state=paused_no_progress] [role=status]",
            text: I18n.t("wa_profile_discovery.adaptive.next_step.no_new_information", locale: lang)
          assert_select "#wa-discovery-next-action a[href=?]", workflow(review: 1)
          assert_select "#profile-discovery-generate-form", count: 0
          refute_includes response.body, "translation missing"
        end
      end
    end

    # A genuinely new reviewed/proposed fact reopens only material planning,
    # instead of looping identical empty rounds or treating pause as approval.
    candidates = [
      { "criterion_id" => "identity:activities", "proposed_state" => "confirmed", "value" => ["Portrait photography"], "reason" => nil, "source_ids" => ["Q-1"] },
      { "criterion_id" => "client_fit:exclusions", "proposed_state" => "confirmed", "value" => "On-location work", "reason" => nil, "source_ids" => ["Q-2"] }
    ]
    draft = @service.preview_evidence!(source_digest: @source, base_revision: row.version, candidates: candidates).fetch("draft")
    accepted = draft.fetch("candidates").find { |candidate| candidate.fetch("criterion_id") == "identity:activities" }
    row = @service.save_adaptive_review!(source_digest: @source, base_revision: row.version, candidates: candidates,
      expected_digest: draft.fetch("digest"), decisions: { accepted.fetch("id") => "accept" }, confirmation: true)
    fresh = @service.adaptive_context!(source_digest: @source, base_revision: row.version).fetch("projection")
    assert_equal "next_action", fresh.dig("planning", "state")
    target = fresh.dig("planning", "targets", 0)
    assert_equal "client_fit:exclusions", target.fetch("criterion_id")
    assert_equal "review_candidate", target.fetch("action")
    assert_no_difference counts do
      Net::HTTP.stub(:start, ->(*) { flunk "Resumed GET must not call provider" }) do
        get workflow
        assert_response :success
        assert_select "#wa-discovery-next-action[data-planning-state=next_action] a[data-next-action=review_candidate][data-next-criterion=?]", target.fetch("criterion_id")
        assert_select "#wa-discovery-next-action[data-planning-state=paused_no_progress]", count: 0
      end
    end
    delete sign_out_path
    login(make_test_client("guided-next-action-client@example.test"))
    get workflow
    assert_redirected_to sign_in_path
  end

  test "profession association is an actual owner-private localized quality gap, not inferred from identities" do
    login(@owner)
    row = @service.save_answer!(**answer.except(:option_ids).merge(selected: ["O-1"]))
    row = @service.save_answer!(**answer(base_revision: row.version, question_id: "Q-2").except(:option_ids).merge(selected: ["O-1"]))
    row = @service.start_adaptive!(source_digest: @source, base_revision: row.version, locale: "en", confirmation: true)
    row = @service.register_adaptive_entities!(source_digest: @source, base_revision: row.version,
      declarations: [{ "kind" => "profession", "label" => "Photographer", "source_ids" => ["Q-1"] },
        { "kind" => "skill", "label" => "Portrait lighting", "source_ids" => ["Q-2"] }], confirmation: true)
    skill = row.payload.fetch("entities").find { |entity| entity.fetch("kind") == "skill" }.fetch("id")
    criterion = "hard_skills:skill:#{skill}:profession_refs"
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count"] do
      Net::HTTP.stub(:start, ->(*) { flunk "Quality drilldown must not call provider" }) do
        %w[ru en hy es].each do |lang|
          post language_path, params: { locale: lang, return_to: workflow }
          get workflow(quality_rubric: "hard_skills")
          assert_response :success
          label = I18n.t!("wa_profile_discovery.quality_details.fields.profession_refs", locale: lang)
          assert_select "[data-quality-criterion='#{criterion}'][data-quality-status='missing'] summary .text-break", text: "#{label} · Portrait lighting"
          %w[unpresented_profession profession_selection_mismatch profession_selection_required profession_source_changed].each do |code|
            assert I18n.exists?("wa_profile_discovery.evidence.reasons.#{code}", lang)
          end
          refute_includes response.body, "translation missing"
        end
      end
    end
  end

  test "service opportunity HTTP selection is free, generation explicit and review private and idempotent" do
    login(@owner)
    row = @service.save_answer!(**answer.except(:option_ids).merge(selected: ["O-1"]))
    row = @service.save_answer!(**answer(base_revision: row.version, question_id: "Q-2").except(:option_ids).merge(selected: ["O-1"]))
    row = @service.start_adaptive!(source_digest: @source, base_revision: row.version, locale: "en", confirmation: true)
    row = @service.register_adaptive_entities!(source_digest: @source, base_revision: row.version,
      declarations: [{ "kind" => "skill", "label" => "Portrait lighting", "source_ids" => ["Q-1"] },
        { "kind" => "skill", "label" => "Studio setup", "source_ids" => ["Q-1"] }], confirmation: true)
    skills = row.payload.fetch("entities").index_by { |entity| entity.fetch("label") }
    skill = skills.fetch("Portrait lighting").fetch("id")
    other_skill = skills.fetch("Studio setup").fetch("id")
    prefix = "hard_skills:skill:#{skill}:"
    candidates = { "level" => "independent", "autonomy" => "independent", "willingness" => "actively_offer" }.map do |field, value|
      { "criterion_id" => prefix + field, "proposed_state" => "confirmed", "value" => value, "reason" => nil, "source_ids" => ["Q-1"] }
    end
    candidates += candidates.map { |candidate| candidate.merge("criterion_id" => candidate.fetch("criterion_id").sub(skill, other_skill)) }
    draft = @service.preview_evidence!(source_digest: @source, base_revision: row.version, candidates: candidates).fetch("draft")
    row = @service.save_adaptive_review!(source_digest: @source, base_revision: row.version, candidates: candidates,
      expected_digest: draft.fetch("digest"), decisions: draft.fetch("candidates").to_h { |candidate| [candidate.fetch("id"), "accept"] }, confirmation: true)
    args = { source_digest: @source, base_revision: row.version, skill_ids: [skill] }
    path = workflow(commercial: "services", skill_ids: [skill])
    second_args = args.merge(skill_ids: [skill, other_skill].sort)
    second_path = workflow(commercial: "services", skill_ids: second_args.fetch(:skill_ids))
    adapter = OwnerIntelligence::AdaptiveOpportunityGeneration
    requests = []
    proposal = { "services" => [{ "label" => "Studio portraits", "skill_ids" => [skill],
      "criterion_ids" => %w[level autonomy willingness].map { |field| prefix + field },
      "client_problem" => "Needs a portrait", "outcome" => "Proposed portraits", "scope" => "One subject",
      "acceptance" => "Agree selection", "prerequisites" => ["Studio access"], "exclusions" => [],
      "inputs" => ["Brief"], "deliverables" => ["Portrait images"] }] }
    response = Struct.new(:code, :body).new("200", JSON.generate(status: "completed", id: "synthetic-http-opportunity",
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(proposal) }] }],
      usage: { cost_in_usd_ticks: 100_000, input_tokens: 100, output_tokens: 50 }))
    http = Object.new
    http.define_singleton_method(:request) { |req| requests << JSON.parse(req.body); response }
    old_key = ENV["XAI_API_KEY"]
    ENV["XAI_API_KEY"] = "xai-synthetic-test-only-no-network-key"
    adapter.stub(:enabled?, true) do
      Net::HTTP.stub(:start, ->(*) { flunk "GET or invalid POST must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count"] do
          get workflow(commercial: "services")
          assert_response :success
          assert_select "#adaptive-opportunity-select-form input[type=checkbox]", count: 2
          assert_select "#adaptive-opportunity-select-form input[checked]", count: 0
          get path
          assert_response :success
          assert_select "#adaptive-opportunity-generate-form button[name=paid_consent][data-wa-confirm-kind=paid]"
          DevelopmentAiPolicy.stub(:uncapped?, true) do
            get path
            assert_response :success
            assert_select "#adaptive-opportunity-generate-form button[name=paid_consent][value='1']:not([data-wa-confirm-kind]):not([data-turbo-confirm])"
            assert_select "#adaptive-opportunity-generate-form input[name=paid_consent]", count: 0
          end
          get workflow(commercial: "services", skill_ids: ["E-#{"f" * 64}"])
          assert_response :not_found
          post generate_owner_discovery_opportunities_path, params: args
          assert_response :unprocessable_entity
          post generate_owner_discovery_opportunities_path, params: args.merge(skill_ids: [skill, skill], paid_consent: "1")
          assert_response :unprocessable_entity
        end
      end
      Net::HTTP.stub(:start, ->(*_args, **_kwargs, &block) { block.call(http) }) do
        assert_difference "AiSpendEntry.count", 1 do
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            post generate_owner_discovery_opportunities_path, params: args.merge(paid_consent: "1")
            assert_redirected_to path
          end
        end
        revised_proposal = { "services" => [proposal.fetch("services").sole.merge("scope" => "Two portrait sessions")] }
        revised_response = Struct.new(:code, :body).new("200", JSON.generate(status: "completed", id: "synthetic-http-opportunity-replacement",
          output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(revised_proposal) }] }],
          usage: { cost_in_usd_ticks: 100_000, input_tokens: 100, output_tokens: 50 }))
        http.define_singleton_method(:request) { |req| requests << JSON.parse(req.body); revised_response }
        assert_difference "AiSpendEntry.count", 1 do
          post generate_owner_discovery_opportunities_path, params: second_args.merge(paid_consent: "1")
          assert_redirected_to second_path
        end
      end
    end
    assert_equal 2, requests.size
    adapter.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Recovery/review must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ServiceOffering.count", "ProfessionalContextSnapshot.count"] do
          get path
          assert_response :success
          assert_select "#adaptive-opportunity-review-form [data-opportunity-candidate]", count: 1
          assert_select "#adaptive-opportunity-review-form input[type=radio][checked]", count: 0
          preview = adapter.new(owner: @owner, profile: @profile).recover!(**args)
          id = preview.fetch("services").sole.fetch("id")
          command = args.merge(expected_digest: preview.fetch("digest"), decisions: { id => "accept" }, confirmation: "1")
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            post review_owner_discovery_opportunities_path, params: command.except(:confirmation)
            assert_response :unprocessable_entity
            post review_owner_discovery_opportunities_path, params: command.merge(expected_digest: "f" * 64)
            assert_redirected_to path
          end
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            post review_owner_discovery_opportunities_path, params: command
            assert_redirected_to path
          end
          assert_equal "private_reviewed_candidate", @service.read.dig("plan", "commercial_candidates", id, "state")
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            post review_owner_discovery_opportunities_path, params: command
            assert_redirected_to path
            get path
            assert_response :success
            assert_select "[data-opportunity-reviewed]"
            assert_select "#adaptive-opportunity-review-form", count: 0
          end
          list_path = workflow(commercial: "candidates")
          detail_path = workflow(commercial: "candidates", candidate_id: id)
          before_replace = @service.read
          old = before_replace.dig("plan", "commercial_candidates", id)
          replacement_args = second_args.merge(base_revision: before_replace.fetch("revision"))
          settled = adapter.new(owner: @owner, profile: @profile).recover_for_review!(**replacement_args)
          replacement = settled.fetch("preview").fetch("services").sole
          assert_equal id, replacement.fetch("id")
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            post review_owner_discovery_opportunities_path, params: replacement_args.merge(
              expected_digest: settled.dig("preview", "digest"), decisions: { id => "accept" }, confirmation: "1")
            assert_redirected_to second_path
          end
          reviewed = @service.read
          request = settled.fetch("request_digest")
          assert_equal old, reviewed.dig("plan", "commercial_candidates", id)
          assert_equal "existing_preserved", reviewed.dig("plan", "commercial_reviews", request, "decisions", id, "outcome")
          preview_path = workflow(commercial: "candidates", candidate_id: id, replacement_review: request)
          replace = { source_digest: @source, base_revision: reviewed.fetch("revision"), candidate_id: id,
            expected_candidate_digest: old.fetch("candidate_digest"), review_request_digest: request,
            expected_replacement_digest: GuidedDiscovery::Plan.digest(replacement), confirmation: "1" }
          assert_no_difference ["ProfessionalDiscoveryRevision.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
            get detail_path
            assert_response :success
            assert_select "[data-commercial-replacement-review='#{request}']"
            get preview_path
            assert_response :success
            assert_select "[data-commercial-replacement-preview]", text: /Two portrait sessions/
            assert_select "#adaptive-commercial-replace-form button[name=confirmation][data-wa-confirm-kind=overwrite]"
            get workflow(commercial: "candidates", candidate_id: id, replacement_review: "f" * 64)
            assert_response :not_found
            post replace_owner_discovery_commercial_candidate_path, params: replace.except(:confirmation)
            assert_response :unprocessable_entity
            post replace_owner_discovery_commercial_candidate_path, params: replace.merge(expected_replacement_digest: "f" * 64)
            assert_redirected_to list_path
            post replace_owner_discovery_commercial_candidate_path, params: replace.merge(base_revision: reviewed.fetch("revision") - 1)
            assert_redirected_to list_path
          end
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            post replace_owner_discovery_commercial_candidate_path, params: replace
            assert_redirected_to detail_path
          end
          current = @service.read
          assert_equal replacement, current.dig("plan", "commercial_candidates", id, "candidate")
          assert_equal reviewed.dig("plan", "commercial_reviews"), current.dig("plan", "commercial_reviews")
          assert_equal 1, current.dig("plan", "commercial_candidate_replacements").size
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            post replace_owner_discovery_commercial_candidate_path, params: replace
            assert_redirected_to detail_path
            get detail_path
            assert_select "[data-commercial-candidate-content]", text: /Two portrait sessions/
            assert_select "[data-commercial-replacement-review='#{request}']", count: 0
          end
          retained = current.dig("plan", "commercial_candidates", id)
          revoke = { source_digest: @source, base_revision: current.fetch("revision"), candidate_id: id,
            expected_candidate_digest: retained.fetch("candidate_digest"), confirmation: "1" }
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            get list_path
            assert_response :success
            assert_select "[data-commercial-candidate='#{id}'][data-commercial-state='current_private_candidate']"
            get detail_path
            assert_response :success
            assert_select "[data-commercial-candidate-content]", text: /Studio portraits/
            assert_select "#adaptive-commercial-revoke-form button[name=confirmation][data-wa-confirm-kind=overwrite]"
            get workflow(commercial: "candidates", candidate_id: "OP-#{"f" * 64}")
            assert_response :not_found
            get workflow(commercial: "candidates", commercial_page: "2")
            assert_response :not_found
            post revoke_owner_discovery_commercial_candidate_path, params: revoke.except(:confirmation)
            assert_response :unprocessable_entity
            post revoke_owner_discovery_commercial_candidate_path, params: revoke.merge(expected_candidate_digest: "f" * 64)
            assert_redirected_to list_path
          end
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            post revoke_owner_discovery_commercial_candidate_path, params: revoke
            assert_redirected_to list_path
          end
          assert_empty @service.read.dig("plan", "commercial_candidates")
          assert @service.read.dig("plan", "commercial_candidate_revocations", id)
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            post revoke_owner_discovery_commercial_candidate_path, params: revoke
            assert_redirected_to list_path
            get list_path
            assert_response :success
            assert_select "[data-commercial-empty]"
            get detail_path
            assert_response :not_found
            delete sign_out_path
            login(make_test_client("guided-http-opportunity-client@example.test"))
            get list_path
            assert_redirected_to sign_in_path
            post revoke_owner_discovery_commercial_candidate_path, params: revoke
            assert_redirected_to sign_in_path
            get preview_path
            assert_redirected_to sign_in_path
            post replace_owner_discovery_commercial_candidate_path, params: replace
            assert_redirected_to sign_in_path
            get path
            assert_redirected_to sign_in_path
            post generate_owner_discovery_opportunities_path, params: args.merge(paid_consent: "1")
            assert_redirected_to sign_in_path
          end
        end
      end
    end
  ensure
    ENV["XAI_API_KEY"] = old_key
  end

  test "owner can inspect current B1 portfolio evidence and restricted rights before AI and source edits hide stale cases" do
    owner = make_test_owner("guided-b1-private-portfolio@example.test")
    profile = owner.create_owner_workspace!.create_professional_profile!
    discovery = OwnerIntelligence::ProfessionalDiscovery.new(owner: owner, profile: profile)
    source = discovery.read.fetch("source_digest")
    row = discovery.append_round!(source_digest: source, base_revision: 0, locale: "en", proposal: {
      "questions" => [
        { "text" => "Which work did you personally perform on a restricted booking project?", "multiple" => false,
          "options" => ["Local duplicate booking reproduction", "No such work"], "source_ids" => [] },
        { "text" => "Which booking practice case can you document?", "multiple" => false,
          "options" => ["Synthetic concurrent booking regression", "No practice case"], "source_ids" => [] }
      ] })
    row = discovery.save_answer!(source_digest: source, base_revision: row.version, question_id: "Q-1", selected: ["O-1"],
      note: "Reproduced duplicate submissions using local disposable data. Not permitted to share the project.")
    row = discovery.save_answer!(source_digest: source, base_revision: row.version, question_id: "Q-2", selected: ["O-1"],
      note: "Designed a concurrent booking regression example; no linked artifact yet.")
    row = discovery.start_adaptive!(source_digest: source, base_revision: row.version, locale: "en", confirmation: true)
    private_label = "Restricted booking reproduction"
    practice_label = "Synthetic booking regression"
    row = discovery.register_adaptive_entities!(source_digest: source, base_revision: row.version, confirmation: true,
      declarations: [{ "kind" => "case", "label" => private_label, "source_ids" => ["Q-1"] },
        { "kind" => "case", "label" => practice_label, "source_ids" => ["Q-2"] }])
    private_case = row.payload.fetch("entities").find { |entity| entity.fetch("label") == private_label }.fetch("id")
    practice_case = row.payload.fetch("entities").find { |entity| entity.fetch("label") == practice_label }.fetch("id")
    candidates = [
      { "criterion_id" => "portfolio:case:#{private_case}:contribution", "proposed_state" => "confirmed",
        "value" => "Reproduced duplicate submissions locally", "reason" => nil, "source_ids" => ["Q-1"] },
      { "criterion_id" => "portfolio:case:#{private_case}:sharing_rights", "proposed_state" => "excluded",
        "value" => nil, "reason" => "Not permitted to share the project", "source_ids" => ["Q-1"] },
      { "criterion_id" => "portfolio:case:#{practice_case}:contribution", "proposed_state" => "confirmed",
        "value" => "Designed a concurrent booking regression example", "reason" => nil, "source_ids" => ["Q-2"] }
    ]
    draft = discovery.preview_evidence!(source_digest: source, base_revision: row.version, candidates: candidates).fetch("draft")
    row = discovery.save_adaptive_review!(source_digest: source, base_revision: row.version, candidates: candidates,
      expected_digest: draft.fetch("digest"), decisions: draft.fetch("candidates").to_h { |candidate| [candidate.fetch("id"), "accept"] }, confirmation: true)
    path = workflow(commercial: "portfolio_faq")
    foreign = make_test_owner("guided-b1-private-portfolio-foreign@example.test")
    foreign.create_owner_workspace!.create_professional_profile!
    client = make_test_client("guided-b1-private-portfolio-client@example.test")
    login(owner)
    Net::HTTP.stub(:start, ->(*) { flunk "Case inspection must not call provider" }) do
      assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)",
        "ActivityEvent.count", "DomainOutboxEvent.count", "ServiceOffering.count"] do
        %w[ru en hy es].each do |lang|
          post language_path, params: { locale: lang, return_to: path }
          get path
          assert_response :success
          assert_equal "private, no-store", response.headers["Cache-Control"]
          assert_select "[data-pf-case-row='#{private_case}'][data-pf-case-state='private_only']", text: /#{private_label}/ do
            assert_select "input[type=checkbox]", count: 0
            assert_select "details:not([open]) summary", text: I18n.t("wa_profile_discovery.portfolio_faq.states.private_only", locale: lang)
            assert_select "[data-pf-fact='portfolio:case:#{private_case}:sharing_rights']", text: /Not permitted to share/
            assert_select "a[href='#{workflow(question_id: "Q-1")}']"
            assert_select "a[data-pf-case-quality='#{private_case}']", text: I18n.t("wa_profile_discovery.portfolio_faq.case_details", locale: lang)
          end
          assert_select "[data-pf-case-row='#{practice_case}'][data-pf-case-state='evidence_gap']", text: /#{practice_label}/ do
            assert_select "input[type=checkbox][name='case_ids[]'][value='#{practice_case}']:not([checked])"
            assert_select "[data-pf-fact='portfolio:case:#{practice_case}:evidence']", text: /#{Regexp.escape(I18n.t("wa_profile_discovery.quality_details.statuses.missing", locale: lang))}/
          end
          assert_select "#adaptive-portfolio-faq-select-form input[name='case_ids[]']", count: 1
          assert_select "#adaptive-portfolio-faq-generate-form", count: 0
        end
        get workflow(commercial: "portfolio_faq", case_ids: [private_case])
        assert_response :not_found
      end

      row = discovery.save_adaptive_answer!(source_digest: source, base_revision: row.version, question_id: "Q-2", selected: ["O-2"], note: "")
      assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
        get path
        assert_response :success
        assert_select "[data-pf-stale-cases='1']"
        assert_select "[data-pf-case-row='#{practice_case}']", count: 0
        refute_includes response.body, practice_label
        assert_select "[data-pf-case-row='#{private_case}'][data-pf-case-state='private_only']"
        assert_select "#adaptive-portfolio-faq-select-form", count: 0
        assert_select "#adaptive-portfolio-faq-generate-form", count: 0
      end
      row = discovery.save_adaptive_answer!(source_digest: source, base_revision: row.version, question_id: "Q-1", selected: ["O-2"], note: "")
      assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
        get path
        assert_response :success
        assert_select "[data-pf-stale-cases='2']"
        assert_select "[data-pf-case-row]", count: 0
        refute_includes response.body, private_label
        refute_includes response.body, "Not permitted to share the project"
        delete sign_out_path
        login(foreign)
        get workflow(commercial: "portfolio_faq", case_ids: [practice_case])
        assert_response :not_found
        refute_includes response.body, practice_label
        delete sign_out_path
        login(client)
        get path
        assert_redirected_to sign_in_path
      end
    end
  end

  test "owner can declare an exact private case once without fabricating evidence or using AI" do
    login(@owner)
    row = @service.save_answer!(**answer.except(:option_ids).merge(selected: ["O-1"]))
    row = @service.save_answer!(**answer(base_revision: row.version, question_id: "Q-2").except(:option_ids).merge(selected: ["O-1"]))
    row = @service.start_adaptive!(source_digest: @source, base_revision: row.version, locale: "en", confirmation: true)
    input = { "label" => "Studio product lighting exercise", "case_problem" => "Neutral reference photo",
      "contribution" => "I arranged the lighting", "case_solution" => "Diffused the light and measured exposure",
      "outcome" => "Captured a neutral reference photo", "case_methods" => "Light meter; Diffusion" }
    id = GuidedDiscovery::AdaptivePlan.entity_identity("case", input.fetch("label"))
    list = workflow(commercial: "portfolio_faq")
    path = workflow(commercial: "portfolio_faq", case_detail_id: id)
    args = { source_digest: @source, base_revision: row.version, confirmation: "1",
      case_declaration_attested: "1", case_declaration: input }
    endpoint = owner_discovery_case_declaration_path
    Net::HTTP.stub(:start, ->(*) { flunk "Manual case intake cannot call AI or network" }) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ServiceOffering.count",
        "ProfessionalContextSnapshot.count", "ActiveStorage::Attachment.count"] do
        assert_no_difference "ProfessionalDiscoveryRevision.count" do
          %w[ru hy es en].each do |lang|
            post language_path, params: { locale: lang, return_to: list }
            get list
            assert_response :success
            assert_select "#wa-pf-case-declaration summary", text: I18n.t("wa_profile_discovery.portfolio_faq.case_declaration_add", locale: lang)
            assert_select "#adaptive-case-declaration-form input[name='case_declaration[label]'][required]"
            assert_select "#adaptive-case-declaration-form textarea", count: 5
          end
          post endpoint, params: args.except(:case_declaration_attested)
          assert_response :unprocessable_entity
          post endpoint, params: args.merge(case_declaration: input.merge("sharing_rights" => "yes"))
          assert_response :unprocessable_entity
          post endpoint, params: args.merge(case_declaration: input.merge("label" => ""))
          assert_response :unprocessable_entity
          assert_select "#wa-pf-case-declaration[open] [role=alert]"
          assert_select "#case_declaration_contribution", text: input.fetch("contribution")
        end
        assert_difference "ProfessionalDiscoveryRevision.count", 1 do
          post endpoint, params: args
          assert_response :see_other
          assert_redirected_to path
          post endpoint, params: args
          assert_redirected_to path
        end
        current = @profile.professional_discovery_revisions.order(:version).last
        entity = current.payload.fetch("entities").sole
        assert_equal id, entity.fetch("id")
        assert_equal row.payload.fetch("questions"), current.payload.fetch("questions")
        assert_equal row.payload.fetch("answers"), current.payload.fetch("answers")
        assert_equal GuidedDiscovery::Quality::CASE_DRAFT_VERSION, entity.fetch("case_draft_version")
        assert_equal GuidedDiscovery::CaseDeclaration::FIELDS.sort, entity.dig("owner_case_declaration", "field_digests").keys.sort
        refute_includes entity.to_json, input.fetch("contribution")
        source = entity.fetch("source_refs").sole.fetch("id")
        assert_match(/\ACD-[0-9a-f]{64}\z/, source)
        facts = current.payload.fetch("reviews").values.map { |review| review.fetch("fact") }
        assert_equal 5, facts.size
        assert facts.all? { |fact| fact.fetch("state") == "confirmed" && fact.fetch("source_refs").any? { |ref| ref.fetch("id") == source } }
        assert_equal ["Light meter", "Diffusion"], facts.find { |fact| fact.fetch("criterion_id").end_with?(":case_methods") }.fetch("value")
        checks = @service.adaptive_context!(source_digest: @source, base_revision: current.version).dig("projection", "quality", "checks").index_by { |check| check.fetch("id") }
        GuidedDiscovery::CaseDeclaration::FIELDS.each do |field|
          assert_equal "satisfied", checks.fetch("portfolio:case:#{id}:#{field}").fetch("status")
        end
        %w[evidence sharing_rights].each do |field|
          assert_equal "missing", checks.fetch("portfolio:case:#{id}:#{field}").fetch("status")
        end
        assert_equal "missing", checks.fetch("portfolio:case_inventory").fetch("status")
        assert_no_difference "ProfessionalDiscoveryRevision.count" do
          get path
          assert_response :success
          assert_select "[data-pf-case-draft]", text: /I arranged the lighting/
          assert_select "[data-pf-draft-evidence] [data-pf-fact]", count: 2
          post endpoint, params: args.merge(base_revision: current.version)
          assert_redirected_to path
          post endpoint, params: args.merge(base_revision: current.version, case_declaration: input.merge("outcome" => "Changed outcome"))
          assert_response :unprocessable_entity
          assert_equal current.id, @profile.professional_discovery_revisions.order(:version).last.id
          %w[contribution sharing_rights evidence].each do |field|
            candidate = { "criterion_id" => "portfolio:case:#{id}:#{field}", "proposed_state" => "confirmed",
              "value" => "Unbound claim", "reason" => nil, "source_ids" => [source] }
            assert_raises(OwnerIntelligence::ProfessionalDiscovery::Invalid) do
              @service.preview_evidence!(source_digest: @source, base_revision: current.version, candidates: [candidate])
            end
          end
          assert_raises(OwnerIntelligence::ProfessionalDiscovery::Invalid) do
            @service.register_adaptive_entities!(source_digest: @source, base_revision: current.version, confirmation: true,
              declarations: [{ "kind" => "case", "label" => "Another case", "source_ids" => [source] }])
          end
          duplicate = @service.register_adaptive_entities!(source_digest: @source, base_revision: current.version, confirmation: true,
            declarations: [{ "kind" => "case", "label" => input.fetch("label"), "source_ids" => ["Q-1"] }])
          assert_equal entity, duplicate.payload.fetch("entities").sole
          delete sign_out_path
          foreign = make_test_owner("guided-foreign-case-declaration@example.test")
          foreign.create_owner_workspace!.create_professional_profile!
          login(foreign)
          get path
          assert_response :not_found
          post endpoint, params: args
          assert_includes [404, 409, 422], response.status
          refute_includes response.body, input.fetch("contribution")
          delete sign_out_path
          login(make_test_client("guided-client-case-declaration@example.test"))
          post endpoint, params: args
          assert_redirected_to sign_in_path
        end
      end
    end
  end

  test "preparing a current case draft is owner scoped explicit free and replay safe" do
    login(@owner)
    row = @service.save_answer!(**answer.except(:option_ids).merge(selected: ["O-1"]))
    row = @service.save_answer!(**answer(base_revision: row.version, question_id: "Q-2").except(:option_ids).merge(selected: ["O-1"]))
    row = @service.start_adaptive!(source_digest: @source, base_revision: row.version, locale: "en", confirmation: true)
    row = @service.register_adaptive_entities!(source_digest: @source, base_revision: row.version, confirmation: true,
      declarations: [{ "kind" => "case", "label" => "Studio portrait lighting practice", "source_ids" => ["Q-1"] }])
    id = row.payload.fetch("entities").sole.fetch("id")
    path = workflow(commercial: "portfolio_faq", case_detail_id: id)
    args = { source_digest: @source, base_revision: row.version, case_id: id, confirmation: "1" }
    Net::HTTP.stub(:start, ->(*) { flunk "Case draft preparation is free" }) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ServiceOffering.count", "ProfessionalContextSnapshot.count"] do
        assert_no_difference "ProfessionalDiscoveryRevision.count" do
          get path
          assert_response :success
          assert_select "#adaptive-case-draft-form"
          patch owner_discovery_case_draft_path, params: args.except(:confirmation)
          assert_response :unprocessable_entity
          patch owner_discovery_case_draft_path, params: args.merge(case_id: "E-#{"0" * 64}")
          assert_response :not_found
        end
        assert_difference "ProfessionalDiscoveryRevision.count", 1 do
          patch owner_discovery_case_draft_path, params: args
          assert_redirected_to path
          patch owner_discovery_case_draft_path, params: args
          assert_redirected_to path
        end
        assert_no_difference "ProfessionalDiscoveryRevision.count" do
          %w[en ru hy es].each do |lang|
            post language_path, params: { locale: lang, return_to: path }
            get path
            assert_response :success
            assert_select "[data-pf-case-draft] [data-pf-fact]", count: 7
            assert_select "[data-pf-draft-evidence] [data-pf-fact]", count: 2
            assert_select "[data-pf-case-draft]", text: /#{Regexp.escape(I18n.t("wa_profile_discovery.quality_details.fields.case_problem", locale: lang))}/
            assert_select "#adaptive-case-draft-form", count: 0
            gap_actions = css_select("[data-pf-gap-actions] a[data-pf-draft-gap-page]")
            gap_pages = gap_actions.map { |node| node["data-pf-draft-gap-page"] }
            assert_equal gap_pages.uniq, gap_pages
            gap_criteria = gap_actions.flat_map { |node| node["data-pf-draft-gap-criteria"].to_s.split(" ") }
            assert_equal gap_criteria.uniq, gap_criteria
            expected_criteria = %w[case_problem contribution case_solution outcome case_methods evidence sharing_rights].map { |field| "portfolio:case:#{id}:#{field}" }
            assert_equal expected_criteria.sort, gap_criteria.sort
            gap_actions.each do |node|
              node["data-pf-draft-gap-criteria"].split.each do |criterion|
                assert_includes node.text, I18n.t("wa_profile_discovery.quality_details.fields.#{criterion.split(":").last}", locale: lang)
              end
              assert_equal workflow(quality_rubric: "portfolio", quality_page: node["data-pf-draft-gap-page"]), node["href"]
            end
          end
          delete sign_out_path
          foreign = make_test_owner("guided-foreign-case-draft@example.test")
          foreign.create_owner_workspace!.create_professional_profile!
          login(foreign)
          get path
          assert_response :not_found
          patch owner_discovery_case_draft_path, params: args
          assert_response :see_other
          delete sign_out_path
          login(make_test_client("guided-client-case-draft@example.test"))
          patch owner_discovery_case_draft_path, params: args
          assert_redirected_to sign_in_path
        end
      end
    end
  end

  test "private case file persists real bytes without raising quality, replacement and rights revocation are scoped" do
    login(@owner)
    row = @service.save_answer!(**answer.except(:option_ids).merge(selected: ["O-1"]))
    row = @service.save_answer!(**answer(base_revision: row.version, question_id: "Q-2").except(:option_ids).merge(selected: ["O-1"]))
    row = @service.start_adaptive!(source_digest: @source, base_revision: row.version, locale: "en", confirmation: true)
    declaration = { "kind" => "case", "label" => "Studio portrait lighting practice", "source_ids" => ["Q-1"] }
    row = @service.register_adaptive_entities!(source_digest: @source, base_revision: row.version, confirmation: true, declarations: [declaration])
    id = row.payload.fetch("entities").sole.fetch("id")
    path = workflow(commercial: "portfolio_faq", case_detail_id: id)
    args = { source_digest: @source, base_revision: row.version, case_id: id,
      artifact_action: "upload", artifact_permission: "1", confirmation: "1" }
    bytes = "Synthetic portrait lighting test: diffuser moved to camera left. No client data.\n"
    upload = ->(body = bytes, name = "lighting-notes.txt", type = "text/plain") do
      Rack::Test::UploadedFile.new(StringIO.new(body), type, original_filename: name)
    end
    quality = @service.adaptive_context!(source_digest: @source, base_revision: row.version).dig("projection", "quality", "quality_ratio")
    Net::HTTP.stub(:start, ->(*) { flunk "File binding must not invoke AI or network" }) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ServiceOffering.count", "ProfessionalContextSnapshot.count"] do
        assert_no_difference ["ProfessionalDiscoveryRevision.count", "ActiveStorage::Attachment.count", "ActiveStorage::Blob.count"] do
          get path
          assert_select "#wa-pf-case-artifact[data-pf-artifact-state='missing']"
          assert_select "a[data-pf-evidence-task-action='upload'][href='#adaptive-case-artifact-form']", count: 1
          @evidence_task_id = css_select("[data-pf-evidence-task]").sole["data-pf-evidence-task"]
          criterion = "portfolio:case:#{id}:evidence"
          checks = @service.adaptive_context!(source_digest: @source, base_revision: row.version).dig("projection", "quality", "checks")
            .select { |check| check.fetch("rubric") == "portfolio" }
          @evidence_quality_path = workflow(quality_rubric: "portfolio", quality_page: checks.index { |check| check.fetch("id") == criterion } / OwnerSetupController::DISCOVERY_QUALITY_PAGE_SIZE + 1)
          %w[ru en hy es].each do |locale|
            post language_path, params: { locale: locale, return_to: @evidence_quality_path }
            get @evidence_quality_path
            assert_response :success
            assert_select "[data-quality-criterion=?] a[data-pf-evidence-task=?][href=?]", criterion, @evidence_task_id,
              "#{path}#adaptive-case-artifact-form", text: I18n.t("wa_profile_discovery.portfolio_faq.evidence_task.upload", locale: locale), count: 1
            assert_select "[data-pf-evidence-task]", count: 1
          end
          get workflow(quality_rubric: "client_fit")
          assert_select "[data-pf-evidence-task]", count: 0
          patch owner_discovery_case_artifact_path, params: args.except(:confirmation).merge(artifact_file: upload.call)
          assert_response :unprocessable_entity
          patch owner_discovery_case_artifact_path, params: args.except(:artifact_permission).merge(artifact_file: upload.call)
          assert_redirected_to path
          patch owner_discovery_case_artifact_path, params: args.merge(artifact_file: upload.call("plain text", "fake.png", "image/png"))
          assert_redirected_to path
          patch owner_discovery_case_artifact_path, params: args.merge(artifact_file: upload.call("not permitted", "file.html", "text/html"))
          assert_redirected_to path
          patch owner_discovery_case_artifact_path, params: args.merge(artifact_file: upload.call("x" * (GuidedDiscovery::CaseArtifact::MAX_BYTES + 1)))
          assert_redirected_to path
          patch owner_discovery_case_artifact_path, params: args.merge(artifact_file: upload.call, case_id: "E-#{"f" * 64}")
          assert_response :not_found
        end
        assert_difference ["ProfessionalDiscoveryRevision.count", "ActiveStorage::Attachment.count", "ActiveStorage::Blob.count", "ActivityEvent.count", "DomainOutboxEvent.count"], 1 do
          patch owner_discovery_case_artifact_path, params: args.merge(artifact_file: upload.call)
          assert_redirected_to path
          follow_redirect!
          assert_select "[data-pf-artifact-state='attached']"
          assert_select "a[data-pf-evidence-task=?][data-pf-evidence-task-action='review'][href='#adaptive-case-artifact-review']", @evidence_task_id, count: 1
          assert_includes response.body, "lighting-notes.txt"
          refute_includes response.body, bytes
        end
        linked = @profile.professional_discovery_revisions.order(version: :desc).first
        binding = linked.payload.fetch("case_artifacts").fetch(id)
        attachment = @profile.discovery_case_files_attachments.find(binding.fetch("attachment_id"))
        assert_equal bytes, attachment.blob.download
        assert_equal Digest::SHA256.hexdigest(bytes), binding.fetch("sha256")
        assert_equal "private_storage", binding.fetch("permission")
        download = owner_discovery_case_artifact_file_path(case_id: id, attachment_id: attachment.id)
        assert_select "a[href=?]", download
        assert_no_difference ["ProfessionalDiscoveryRevision.count", "ActivityEvent.count", "DomainOutboxEvent.count", "AiSpendEntry.count"] do
          get @evidence_quality_path
          assert_select "a[data-pf-evidence-task=?][data-pf-evidence-task-action='review'][href=?]", @evidence_task_id,
            "#{path}#adaptive-case-artifact-review", count: 1
          refute_includes response.body, "lighting-notes.txt"
          refute_includes response.body, binding.fetch("sha256")
          refute_includes response.body, bytes
        end
        get download
        assert_response :success
        assert_equal bytes, response.body
        assert_equal "application/octet-stream", response.media_type
        assert_equal "nosniff", response.headers["X-Content-Type-Options"]
        assert_includes response.headers["Cache-Control"], "no-store"
        assert_includes response.headers["Content-Disposition"], "attachment"
        assert_equal quality, @service.adaptive_context!(source_digest: @source, base_revision: linked.version).dig("projection", "quality", "quality_ratio")
        packet = @service.adaptive_portfolio_faq_context!(source_digest: @source, base_revision: linked.version,
          case_ids: [id], service_ids: [], policy_ids: [])
        assert_equal "evidence_gap", packet.fetch("cases").sole.fetch("state")
        refute_includes packet.to_json, "lighting-notes.txt"
        refute_includes packet.to_json, binding.fetch("sha256")
        refute_includes @service.adaptive_provider_context!(source_digest: @source, base_revision: linked.version).fetch("input"), "lighting-notes.txt"
        assert_no_difference ["ProfessionalDiscoveryRevision.count", "ActiveStorage::Attachment.count", "ActiveStorage::Blob.count"] do
          patch owner_discovery_case_artifact_path, params: args.merge(artifact_file: upload.call)
          assert_redirected_to path
          patch owner_discovery_case_artifact_path, params: args.merge(base_revision: linked.version, artifact_file: upload.call)
          assert_redirected_to path
        end
        review_args = args.except(:artifact_permission).merge(base_revision: linked.version,
          artifact_action: "review", attachment_id: attachment.id, artifact_review_permission: "1")
        assert_no_difference ["ProfessionalDiscoveryRevision.count", "ActiveStorage::Attachment.count"] do
          patch owner_discovery_case_artifact_path, params: review_args.except(:artifact_review_permission)
          assert_response :unprocessable_entity
          patch owner_discovery_case_artifact_path, params: review_args.merge(attachment_id: attachment.id + 100000)
          assert_response :not_found
        end
        assert_difference "ProfessionalDiscoveryRevision.count", 1 do
          assert_no_difference ["ActiveStorage::Attachment.count", "ActiveStorage::Blob.count"] do
            patch owner_discovery_case_artifact_path, params: review_args
            assert_redirected_to path
            follow_redirect!
            assert_select "[data-pf-artifact-review='reviewed']"
            assert_select "[data-pf-evidence-task]", count: 0
          end
        end
        reviewed = @profile.professional_discovery_revisions.order(version: :desc).first
        check = ->(revision) do
          @service.adaptive_context!(source_digest: @source, base_revision: revision.version).dig("projection", "quality", "checks")
            .find { |item| item.fetch("id") == "portfolio:case:#{id}:evidence" }.fetch("status")
        end
        assert_equal "satisfied", check.call(reviewed)
        get @evidence_quality_path
        assert_select "[data-pf-evidence-task]", count: 0
        projection = @service.adaptive_context!(source_digest: @source, base_revision: reviewed.version).fetch("projection")
        assert_operator Rational(*projection.dig("quality", "quality_ratio")), :>, Rational(*quality)
        artifact_id = projection.fetch("sources").find { |_, src| src["private_case_id"] == id }.first
        assert_raises OwnerIntelligence::ProfessionalDiscovery::Invalid do
          @service.preview_evidence!(source_digest: @source, base_revision: reviewed.version, candidates: [
            { "criterion_id" => "portfolio:case:#{id}:outcome", "proposed_state" => "supported",
              "value" => GuidedDiscovery::CaseArtifact::REVIEW_VALUE, "reason" => nil, "source_ids" => [artifact_id] }
          ])
        end
        assert_no_difference "ProfessionalDiscoveryRevision.count" do
          patch owner_discovery_case_artifact_path, params: review_args
          assert_redirected_to path
          patch owner_discovery_case_artifact_path, params: review_args.merge(base_revision: reviewed.version)
          assert_redirected_to path
        end
        provider = @service.adaptive_provider_context!(source_digest: @source, base_revision: reviewed.version).fetch("input")
        [artifact_id, attachment.blob.filename.to_s, binding.fetch("sha256"), bytes].each { |private_value| refute_includes provider, private_value }
        # Storage corruption cannot satisfy a reviewed criterion.
        attachment.blob.service.upload(attachment.blob.key, StringIO.new("wrong bytes"))
        assert_equal "stale", check.call(reviewed)
        get path
        assert_select "a[data-pf-evidence-task=?][data-pf-evidence-task-action='replace'][href='#adaptive-case-artifact-form']", @evidence_task_id, count: 1
        get @evidence_quality_path
        assert_select "a[data-pf-evidence-task=?][data-pf-evidence-task-action='replace'][href=?]", @evidence_task_id,
          "#{path}#adaptive-case-artifact-form", count: 1
        attachment.blob.service.upload(attachment.blob.key, StringIO.new(bytes))
        assert_equal "satisfied", check.call(reviewed)
        patch owner_discovery_case_artifact_path, params: review_args.merge(base_revision: reviewed.version, artifact_action: "revoke_review")
        assert_redirected_to path
        revoked = @profile.professional_discovery_revisions.order(version: :desc).first
        assert_equal "missing", check.call(revoked)
        get path
        assert_select "a[data-pf-evidence-task=?][data-pf-evidence-task-action='review']", @evidence_task_id, count: 1
        get @evidence_quality_path
        assert_select "a[data-pf-evidence-task=?][data-pf-evidence-task-action='review'][href=?]", @evidence_task_id,
          "#{path}#adaptive-case-artifact-review", count: 1
        assert_equal bytes, attachment.blob.download
        patch owner_discovery_case_artifact_path, params: review_args.merge(base_revision: revoked.version)
        assert_redirected_to path
        linked = @profile.professional_discovery_revisions.order(version: :desc).first
        assert_equal "satisfied", check.call(linked)
        delete sign_out_path
        foreign = make_test_owner("guided-file-foreign@example.test")
        foreign.create_owner_workspace!.create_professional_profile!
        login(foreign)
        get @evidence_quality_path
        assert_response :not_found
        refute_includes response.body, @evidence_task_id
        get download
        assert_response :not_found
        patch owner_discovery_case_artifact_path, params: args.merge(artifact_file: upload.call)
        assert_response :see_other
        patch owner_discovery_case_artifact_path, params: review_args.merge(base_revision: linked.version)
        assert_response :see_other
        delete sign_out_path
        login(make_test_client("guided-file-client@example.test"))
        get @evidence_quality_path
        assert_redirected_to sign_in_path
        get download
        assert_redirected_to sign_in_path
        delete sign_out_path
        login(@owner)
        assert_difference ["ProfessionalDiscoveryRevision.count", "ActiveStorage::Attachment.count", "ActiveStorage::Blob.count"], 1 do
          patch owner_discovery_case_artifact_path, params: args.merge(base_revision: linked.version, artifact_file: upload.call("Revised fictional setup.\n"))
          assert_redirected_to path
        end
        current = @profile.professional_discovery_revisions.order(version: :desc).first
        new_id = current.payload.dig("case_artifacts", id, "attachment_id")
        refute_equal attachment.id, new_id
        assert_equal "stale", check.call(current)
        patch owner_discovery_case_artifact_path, params: review_args.merge(base_revision: current.version)
        assert_response :not_found
        get download
        assert_response :not_found
        assert_equal bytes, attachment.blob.download
        new_download = owner_discovery_case_artifact_file_path(case_id: id, attachment_id: new_id)
        get new_download
        assert_equal "Revised fictional setup.\n", response.body
        current = @service.save_adaptive_answer!(source_digest: @source, base_revision: current.version, question_id: "Q-1", selected: ["O-2"], note: "")
        assert_equal "stale", current.payload.dig("case_artifacts", id, "state")
        assert_nil current.payload.dig("case_artifacts", id, "attachment_id")
        get @evidence_quality_path
        assert_select "[data-pf-evidence-task]", count: 0
        get new_download
        assert_response :not_found
        current = @service.register_adaptive_entities!(source_digest: @source, base_revision: current.version, confirmation: true, declarations: [declaration])
        get path
        assert_select "[data-pf-artifact-state='stale']"
        get new_download
        assert_response :not_found
        patch owner_discovery_case_artifact_path, params: args.merge(base_revision: current.version, artifact_file: upload.call)
        assert_redirected_to path
        current = @profile.professional_discovery_revisions.order(version: :desc).first
        fresh_id = current.payload.dig("case_artifacts", id, "attachment_id")
        assert_no_difference ["ActiveStorage::Attachment.count", "ActiveStorage::Blob.count"] do
          patch owner_discovery_case_artifact_path, params: args.except(:artifact_permission).merge(base_revision: current.version, artifact_action: "remove")
          assert_redirected_to path
          follow_redirect!
          assert_select "[data-pf-artifact-state='missing']"
        end
        get owner_discovery_case_artifact_file_path(case_id: id, attachment_id: fresh_id)
        assert_response :not_found
        assert ActiveStorage::Attachment.exists?(fresh_id)
        assert_equal attachment.id, @service.historical_revision!(id: linked.id).payload.dig("case_artifacts", id, "attachment_id")
      end
    end
  end

  test "private case image preview is owner scoped, inline and limited to verified raster images" do
    login(@owner)
    row = @service.save_answer!(**answer.except(:option_ids).merge(selected: ["O-1"]))
    row = @service.save_answer!(**answer(base_revision: row.version, question_id: "Q-2").except(:option_ids).merge(selected: ["O-1"]))
    row = @service.start_adaptive!(source_digest: @source, base_revision: row.version, locale: "en", confirmation: true)
    declaration = { "kind" => "case", "label" => "Studio image preview sample", "source_ids" => ["Q-1"] }
    row = @service.register_adaptive_entities!(source_digest: @source, base_revision: row.version, confirmation: true, declarations: [declaration])
    id = row.payload.fetch("entities").sole.fetch("id")
    png = Base64.strict_decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScL/nwAAAABJRU5ErkJggg==")
    upload = Rack::Test::UploadedFile.new(StringIO.new(png), "image/png", original_filename: "case.png")
    args = { source_digest: @source, base_revision: row.version, case_id: id,
      artifact_action: "upload", artifact_permission: "1", confirmation: "1", artifact_file: upload }
    path = workflow(commercial: "portfolio_faq", case_detail_id: id)

    assert_difference "ProfessionalDiscoveryRevision.count", 1 do
      patch owner_discovery_case_artifact_path, params: args
      assert_redirected_to path
    end
    current = @profile.professional_discovery_revisions.order(version: :desc).first
    attachment_id = current.payload.dig("case_artifacts", id, "attachment_id")
    preview = owner_discovery_case_artifact_preview_path(case_id: id, attachment_id: attachment_id)
    download = owner_discovery_case_artifact_file_path(case_id: id, attachment_id: attachment_id)

    get path
    assert_response :success
    assert_select "[data-pf-artifact-preview] img[src='#{preview}'][alt='#{I18n.t("wa_profile_discovery.portfolio_faq.artifact_preview_alt", locale: :en)}']"
    get preview
    assert_response :success
    assert_equal png, response.body
    assert_equal "image/png", response.media_type
    assert_includes response.headers["Content-Disposition"], "inline"
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    assert_equal "default-src 'none'; sandbox", response.headers["Content-Security-Policy"]
    assert_equal "same-origin", response.headers["Cross-Origin-Resource-Policy"]
    assert_includes response.headers["Cache-Control"], "no-store"

    get download
    assert_response :success
    assert_equal "application/octet-stream", response.media_type
    assert_includes response.headers["Content-Disposition"], "attachment"

    attachment = @profile.discovery_case_files_attachments.find(attachment_id)
    attachment.blob.service.upload(attachment.blob.key, StringIO.new("corrupt"))
    get preview
    assert_response :not_found

    delete sign_out_path
    foreign = make_test_owner("guided-image-preview-foreign@example.test")
    foreign.create_owner_workspace!.create_professional_profile!
    login(foreign)
    get preview
    assert_response :not_found
  end

  test "owner privately links actual case identities to current skills and services without inferring facts" do
    login(@owner)
    row = @service.save_answer!(**answer.except(:option_ids).merge(selected: ["O-1"]))
    row = @service.save_answer!(**answer(base_revision: row.version, question_id: "Q-2").except(:option_ids).merge(selected: ["O-1"]))
    row = @service.start_adaptive!(source_digest: @source, base_revision: row.version, locale: "en", confirmation: true)
    row = @service.register_adaptive_entities!(source_digest: @source, base_revision: row.version, confirmation: true,
      declarations: [{ "kind" => "case", "label" => "Private portrait practice", "source_ids" => ["Q-1"] },
        { "kind" => "skill", "label" => "Studio lighting", "source_ids" => ["Q-2"] },
        { "kind" => "service", "label" => "Portrait sessions", "source_ids" => ["Q-1"] }])
    ids = row.payload.fetch("entities").to_h { |entity| [entity.fetch("kind"), entity.fetch("id")] }
    id = ids.fetch("case")
    path = workflow(commercial: "portfolio_faq", case_detail_id: id)
    endpoint = owner_discovery_case_associations_path
    args = { source_digest: @source, base_revision: row.version, case_id: id, confirmation: "1", case_links_form: "1",
      case_link_skill_ids: [ids.fetch("skill")], case_link_service_ids: [ids.fetch("service")] }
    quality = @service.adaptive_context!(source_digest: @source, base_revision: row.version).dig("projection", "quality", "quality_ratio")
    Net::HTTP.stub(:start, ->(*) { flunk "Private links cannot call AI or network" }) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ServiceOffering.count",
        "ProfessionalContextSnapshot.count", "ActiveStorage::Attachment.count"] do
        assert_no_difference ["ProfessionalDiscoveryRevision.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
          %w[ru en hy es].each do |lang|
            post language_path, params: { locale: lang, return_to: path }
            get path
            assert_response :success
            assert_select "#wa-pf-case-associations summary", text: /#{Regexp.escape(I18n.t("wa_profile_discovery.portfolio_faq.case_links_title", locale: lang))}/
            assert_select "input[name='case_link_skill_ids[]'][value='#{ids.fetch("skill")}']"
            assert_select "input[name='case_link_service_ids[]'][value='#{ids.fetch("service")}']"
          end
          patch endpoint, params: args.except(:confirmation)
          assert_response :unprocessable_entity
          patch endpoint, params: args.except(:case_links_form)
          assert_response :unprocessable_entity
          patch endpoint, params: args.merge(case_link_skill_ids: ids.fetch("skill"))
          assert_response :unprocessable_entity
          patch endpoint, params: args.merge(case_link_skill_ids: [ids.fetch("service")])
          assert_redirected_to path
          patch endpoint, params: args.merge(case_link_skill_ids: ["E-#{"0" * 64}"])
          assert_redirected_to path
          patch endpoint, params: args.merge(case_id: ids.fetch("skill"))
          assert_response :not_found
        end
        assert_difference ["ProfessionalDiscoveryRevision.count", "ActivityEvent.count", "DomainOutboxEvent.count"], 1 do
          patch endpoint, params: args
          assert_redirected_to path
          follow_redirect!
          assert_select "#wa-pf-case-associations[data-pf-association-state='self_reported']"
          assert_select "#case-link-#{ids.fetch("skill")}[checked]"
          assert_select "#case-link-#{ids.fetch("service")}[checked]"
        end
        linked = @profile.professional_discovery_revisions.order(version: :desc).first
        assert_equal [ids.fetch("skill"), ids.fetch("service")].sort,
          linked.payload.dig("case_associations", id, "targets").map { |item| item.fetch("id") }
        assert_equal row.payload.fetch("reviews"), linked.payload.fetch("reviews")
        assert_equal quality, @service.adaptive_context!(source_digest: @source, base_revision: linked.version).dig("projection", "quality", "quality_ratio")
        packet = @service.adaptive_portfolio_faq_context!(source_digest: @source, base_revision: linked.version,
          case_ids: [id], service_ids: [], policy_ids: [])
        refute_includes packet.to_json, "case_associations"
        refute_includes @service.adaptive_provider_context!(source_digest: @source, base_revision: linked.version).fetch("input"), "case_associations"
        assert_no_difference ["ProfessionalDiscoveryRevision.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
          patch endpoint, params: args
          assert_redirected_to path
          patch endpoint, params: args.merge(base_revision: linked.version)
          assert_redirected_to path
        end
        corrected = @service.save_adaptive_answer!(source_digest: @source, base_revision: linked.version, question_id: "Q-2", selected: ["O-2"], note: "")
        assert_equal "stale", corrected.payload.dig("case_associations", id, "state")
        assert_equal [ids.fetch("service")], corrected.payload.dig("case_associations", id, "targets").map { |item| item.fetch("id") }
        assert_equal linked.payload.dig("case_associations", id),
          @service.historical_revision!(id: linked.id).payload.dig("case_associations", id)
        get path
        assert_response :success
        assert_select "#wa-pf-case-associations[data-pf-association-state='stale']"
        assert_select "#case-link-#{ids.fetch("skill")}", count: 0
        assert_select "#case-link-#{ids.fetch("service")}[checked]"
        patch endpoint, params: args.except(:case_link_skill_ids, :case_link_service_ids).merge(base_revision: corrected.version)
        assert_redirected_to path
        follow_redirect!
        assert_select "#wa-pf-case-associations[data-pf-association-state='missing']"
      end
    end
    delete sign_out_path
    login(make_test_client("guided-case-association-client@example.test"))
    get path
    assert_redirected_to sign_in_path
    patch endpoint, params: args
    assert_redirected_to sign_in_path
    delete sign_out_path
    foreign = make_test_owner("guided-case-association-foreign@example.test")
    foreign.create_owner_workspace!.create_professional_profile!
    login(foreign)
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count"] do
      get path
      assert_response :not_found
      patch endpoint, params: args
      assert_response :see_other
    end
  end

  test "private case URL is explicit versioned unverified and never included in paid packets" do
    login(@owner)
    row = @service.save_answer!(**answer.except(:option_ids).merge(selected: ["O-1"]))
    row = @service.save_answer!(**answer(base_revision: row.version, question_id: "Q-2").except(:option_ids).merge(selected: ["O-1"]))
    row = @service.start_adaptive!(source_digest: @source, base_revision: row.version, locale: "en", confirmation: true)
    declaration = { "kind" => "case", "label" => "Studio portrait lighting practice", "source_ids" => ["Q-1"] }
    row = @service.register_adaptive_entities!(source_digest: @source, base_revision: row.version, confirmation: true, declarations: [declaration])
    id = row.payload.fetch("entities").sole.fetch("id")
    path = workflow(commercial: "portfolio_faq", case_detail_id: id)
    url = "https://example.com/lighting-practice-private-canary"
    args = { source_digest: @source, base_revision: row.version, case_id: id, case_source_url: url, confirmation: "1" }
    quality = @service.adaptive_context!(source_digest: @source, base_revision: row.version).dig("projection", "quality", "quality_ratio")
    Net::HTTP.stub(:start, ->(*) { flunk "Private source link must not call a provider or fetch URL" }) do
      assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ServiceOffering.count", "ProfessionalContextSnapshot.count"] do
        assert_no_difference ["ProfessionalDiscoveryRevision.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
          get path
          assert_response :success
          assert_select "[data-pf-source-state='missing']"
          get workflow(commercial: "portfolio_faq", case_detail_id: id, case_ids: [id])
          assert_response :not_found
          get workflow(commercial: "portfolio_faq", case_detail_id: "E-#{"f" * 64}")
          assert_response :not_found
          patch owner_discovery_case_source_link_path, params: args.except(:confirmation)
          assert_response :unprocessable_entity
          ["http://example.com/x", "https://name:pass@example.com/x", "https://example.com/x?token=bad",
            "https://example.com/x#fragment", "https://127.0.0.1/x", "https://host.local/x", "https://example.com:8443/x",
            "javascript:alert(1)", "https://example.com/%0a", "https://example.com/#{'x' * 501}"].each do |bad|
            patch owner_discovery_case_source_link_path, params: args.merge(case_source_url: bad)
            assert_redirected_to path
          end
          patch owner_discovery_case_source_link_path, params: args.merge(case_source_url: ["https://example.com"])
          assert_response :unprocessable_entity
          patch owner_discovery_case_source_link_path, params: args.merge(case_id: "E-#{"f" * 64}")
          assert_response :not_found
        end
        assert_difference ["ProfessionalDiscoveryRevision.count", "ActivityEvent.count", "DomainOutboxEvent.count"], 1 do
          patch owner_discovery_case_source_link_path, params: args
          assert_redirected_to path
          follow_redirect!
          assert_select "[data-pf-source-state='self_reported']"
          assert_select "input[name='case_source_url'][value='#{url}']"
          assert_select "a[href='#{url}'][rel='noopener noreferrer'][data-turbo-prefetch='false']"
        end
        linked = @profile.professional_discovery_revisions.order(version: :desc).first
        assert_equal url, linked.payload.dig("case_source_links", id, "url")
        assert_equal quality, @service.adaptive_context!(source_digest: @source, base_revision: linked.version).dig("projection", "quality", "quality_ratio")
        packet = @service.adaptive_portfolio_faq_context!(source_digest: @source, base_revision: linked.version,
          case_ids: [id], service_ids: [], policy_ids: [])
        assert_equal "evidence_gap", packet.fetch("cases").sole.fetch("state")
        refute_includes packet.to_json, url
        refute_includes @service.adaptive_provider_context!(source_digest: @source, base_revision: linked.version).fetch("input"), url
        assert_no_difference ["ProfessionalDiscoveryRevision.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
          patch owner_discovery_case_source_link_path, params: args
          assert_redirected_to path
          patch owner_discovery_case_source_link_path, params: args.merge(base_revision: linked.version)
          assert_redirected_to path
          patch owner_discovery_case_source_link_path, params: args.merge(case_source_url: "https://example.com/different")
          assert_response :see_other
          get workflow(commercial: "portfolio_faq")
          refute_includes response.body, url
        end

        row = @service.save_adaptive_answer!(source_digest: @source, base_revision: linked.version, question_id: "Q-1", selected: ["O-2"], note: "")
        assert_equal "stale", row.payload.dig("case_source_links", id, "state")
        refute_includes row.payload.to_json, url
        assert_equal url, @service.historical_revision!(id: linked.id).payload.dig("case_source_links", id, "url")
        get path
        assert_response :not_found
        row = @service.register_adaptive_entities!(source_digest: @source, base_revision: row.version, confirmation: true, declarations: [declaration])
        get path
        assert_response :success
        assert_select "[data-pf-source-state='stale']"
        refute_includes response.body, url
        args = args.merge(base_revision: row.version)
        patch owner_discovery_case_source_link_path, params: args
        assert_redirected_to path
        current = @service.read.fetch("revision")
        assert_difference "ProfessionalDiscoveryRevision.count", 1 do
          patch owner_discovery_case_source_link_path, params: args.merge(base_revision: current, case_source_url: "")
          assert_redirected_to path
          follow_redirect!
          assert_select "[data-pf-source-state='missing']"
        end
      end
    end
    delete sign_out_path
    client = make_test_client("guided-case-source-client@example.test")
    login(client)
    get path
    assert_redirected_to sign_in_path
    patch owner_discovery_case_source_link_path, params: args
    assert_redirected_to sign_in_path
    delete sign_out_path
    foreign = make_test_owner("guided-case-source-foreign@example.test")
    foreign.create_owner_workspace!.create_professional_profile!
    login(foreign)
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count"] do
      get path
      assert_response :not_found
      patch owner_discovery_case_source_link_path, params: args
      assert_response :see_other
      refute_includes response.body, url
    end
  end

  test "portfolio distinguishes documented absence from missing inventory without requiring AI" do
    login(@owner)
    row = @service.save_answer!(**answer.except(:option_ids).merge(selected: ["O-1"], note: "No portfolio cases yet"))
    row = @service.start_adaptive!(source_digest: @source, base_revision: row.version, locale: "en", confirmation: true)
    path = workflow(commercial: "portfolio_faq")
    Net::HTTP.stub(:start, ->(*) { flunk "Empty portfolio must not call provider" }) do
      assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count"] do
        get path
        assert_response :success
        assert_select "[data-pf-inventory-status='missing']"
        assert_select "#adaptive-portfolio-faq-select-form", count: 0
      end
      candidates = [{ "criterion_id" => "portfolio:case_inventory", "proposed_state" => "excluded",
        "value" => nil, "reason" => "No portfolio cases yet", "source_ids" => ["Q-1"] }]
      draft = @service.preview_evidence!(source_digest: @source, base_revision: row.version, candidates: candidates).fetch("draft")
      row = @service.save_adaptive_review!(source_digest: @source, base_revision: row.version, candidates: candidates,
        expected_digest: draft.fetch("digest"), decisions: draft.fetch("candidates").to_h { |candidate| [candidate.fetch("id"), "accept"] }, confirmation: true)
      assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)"] do
        get path
        assert_response :success
        assert_select "[data-pf-inventory-status='satisfied'][data-pf-inventory-state='excluded']", text: /No portfolio cases yet/
        assert_select "[data-pf-case-row]", count: 0
        assert_select "#adaptive-portfolio-faq-select-form", count: 0
        assert_select "a[data-pf-inventory-quality][href='#{workflow(quality_rubric: "portfolio")}']"
      end
    end
  end

  test "portfolio FAQ HTTP flow sends metadata only and keeps reviewed facts private" do
    login(@owner)
    row = @service.save_answer!(**answer.except(:option_ids).merge(selected: ["O-1"]))
    row = @service.save_answer!(**answer(base_revision: row.version, question_id: "Q-2").except(:option_ids).merge(selected: ["O-1"]))
    row = @service.start_adaptive!(source_digest: @source, base_revision: row.version, locale: "en", confirmation: true)
    row = @service.register_adaptive_entities!(source_digest: @source, base_revision: row.version, confirmation: true,
      declarations: [{ "kind" => "case", "label" => "PRIVATE_HTTP_CASE", "source_ids" => ["Q-1"] },
        { "kind" => "service", "label" => "PRIVATE_HTTP_SERVICE", "source_ids" => ["Q-1"] }])
    case_id = row.payload.fetch("entities").find { |entity| entity.fetch("kind") == "case" }.fetch("id")
    service_id = row.payload.fetch("entities").find { |entity| entity.fetch("kind") == "service" }.fetch("id")
    candidates = [
      { "criterion_id" => "portfolio:case:#{case_id}:contribution", "proposed_state" => "confirmed", "value" => "PRIVATE_HTTP_CONTRIBUTION", "reason" => nil, "source_ids" => ["Q-1"] },
      { "criterion_id" => "services:service:#{service_id}:pricing", "proposed_state" => "quote_only", "value" => nil, "reason" => "PRIVATE_HTTP_PRICE", "source_ids" => ["Q-1"] },
      { "criterion_id" => "consultation:faq", "proposed_state" => "confirmed", "value" => "PRIVATE_HTTP_MANUAL_FAQ", "reason" => nil, "source_ids" => ["Q-1"] }
    ]
    draft = @service.preview_evidence!(source_digest: @source, base_revision: row.version, candidates: candidates).fetch("draft")
    row = @service.save_adaptive_review!(source_digest: @source, base_revision: row.version, candidates: candidates,
      expected_digest: draft.fetch("digest"), decisions: draft.fetch("candidates").to_h { |candidate| [candidate.fetch("id"), "accept"] }, confirmation: true)
    selection = { case_ids: [case_id], service_ids: [service_id], policy_ids: [] }
    args = selection.merge(source_digest: @source, base_revision: row.version)
    # Real HTML forms omit empty checkbox groups. Keep the complete array
    # shape only for direct calls to the internal adapter.
    http_args = args.reject { |_key, value| value.is_a?(Array) && value.empty? }
    path = workflow(commercial: "portfolio_faq", **selection.reject { |_key, ids| ids.empty? })
    adapter = OwnerIntelligence::AdaptivePortfolioFaqGeneration
    proposal = { "case_ids" => ["C1"], "faq" => [{ "question" => "How is the price determined?", "service_id" => "S1", "criterion_ids" => ["F1"] }] }
    provider_response = Struct.new(:code, :body).new("200", JSON.generate(status: "completed", id: "synthetic-http-pf",
      output: [{ type: "message", content: [{ type: "output_text", text: JSON.generate(proposal) }] }],
      usage: { cost_in_usd_ticks: 100_000, input_tokens: 100, output_tokens: 50 }))
    requests = []
    http = Object.new
    http.define_singleton_method(:request) { |req| requests << JSON.parse(req.body); provider_response }
    old_key = ENV["XAI_API_KEY"]
    ENV["XAI_API_KEY"] = "xai-synthetic-test-only-no-network-key"
    adapter.stub(:enabled?, true) do
      Net::HTTP.stub(:start, ->(*) { flunk "GET or invalid POST must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "ProfessionalDiscoveryRevision.count"] do
          get workflow(commercial: "portfolio_faq")
          assert_response :success
          assert_select "#adaptive-portfolio-faq-select-form input[type=checkbox]", count: 2
          assert_select "#adaptive-portfolio-faq-select-form input[checked]", count: 0
          get path
          assert_response :success
          assert_select "#adaptive-portfolio-faq-generate-form button[name=paid_consent][data-wa-confirm-kind=paid]"
          DevelopmentAiPolicy.stub(:uncapped?, true) do
            get path
            assert_response :success
            assert_select "#adaptive-portfolio-faq-generate-form button[name=paid_consent][value='1']:not([data-wa-confirm-kind]):not([data-turbo-confirm])"
            assert_select "#adaptive-portfolio-faq-generate-form input[name=paid_consent]", count: 0
          end
          get workflow(commercial: "portfolio_faq", case_ids: ["E-#{"f" * 64}"])
          assert_response :not_found
          post generate_owner_discovery_portfolio_faq_path, params: http_args
          assert_response :unprocessable_entity
          post generate_owner_discovery_portfolio_faq_path, params: http_args.merge(case_ids: [case_id, case_id], paid_consent: "1")
          assert_response :unprocessable_entity
          post generate_owner_discovery_portfolio_faq_path, params: http_args.merge(policy_ids: ["foreign"], paid_consent: "1")
          assert_response :unprocessable_entity
          post generate_owner_discovery_portfolio_faq_path, params: http_args.merge(policy_ids: "foreign", paid_consent: "1")
          assert_response :unprocessable_entity
          get workflow(commercial: "portfolio_faq", service_ids: [service_id])
          assert_response :success
          assert_select "#adaptive-portfolio-faq-generate-form input[name='case_ids[]']", count: 0
          assert_select "#adaptive-portfolio-faq-generate-form input[name='policy_ids[]']", count: 0
          assert_select "#adaptive-portfolio-faq-generate-form input[name='service_ids[]']", count: 1
        end
      end
      Net::HTTP.stub(:start, ->(*_args, **_kwargs, &block) { block.call(http) }) do
        assert_difference "AiSpendEntry.count", 1 do
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            post generate_owner_discovery_portfolio_faq_path, params: http_args.merge(paid_consent: "1")
            assert_redirected_to path
          end
        end
      end
    end
    assert_equal 1, requests.size
    refute_includes requests.sole.to_json, "PRIVATE_HTTP_"
    refute_includes requests.sole.to_json, case_id
    refute_includes requests.sole.to_json, service_id
    adapter.stub(:enabled?, false) do
      Net::HTTP.stub(:start, ->(*) { flunk "Recovery/review must not call provider" }) do
        assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ServiceOffering.count", "ProfessionalContextSnapshot.count"] do
          get path
          assert_response :success
          assert_select "#adaptive-portfolio-faq-review-form [data-pf-candidate]", count: 2
          assert_select "#adaptive-portfolio-faq-review-form input[type=radio][checked]", count: 0
          assert_includes response.body, "PRIVATE_HTTP_PRICE"
          assert_includes response.body, "PRIVATE_HTTP_MANUAL_FAQ"
          preview = adapter.new(owner: @owner, profile: @profile).recover!(**args)
          faq = preview.fetch("faq").sole.fetch("id")
          portfolio = preview.fetch("cases").sole.fetch("id")
          command = http_args.merge(expected_digest: preview.fetch("digest"), decisions: { faq => "accept", portfolio => "reject" }, confirmation: "1")
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            post review_owner_discovery_portfolio_faq_path, params: command.merge(decisions: { faq => "accept" })
            assert_redirected_to path
          end
          assert_difference "ProfessionalDiscoveryRevision.count", 1 do
            post review_owner_discovery_portfolio_faq_path, params: command
            assert_redirected_to path
          end
          assert_equal [faq], @service.read.dig("plan", "commercial_candidates").keys
          assert_no_difference "ProfessionalDiscoveryRevision.count" do
            post review_owner_discovery_portfolio_faq_path, params: command
            assert_redirected_to path
            get path
            assert_response :success
            assert_select "[data-pf-reviewed]"
            assert_select "#adaptive-portfolio-faq-review-form", count: 0
            delete sign_out_path
            login(make_test_client("guided-http-portfolio-faq-client@example.test"))
            get path
            assert_redirected_to sign_in_path
            post generate_owner_discovery_portfolio_faq_path, params: http_args.merge(paid_consent: "1")
            assert_redirected_to sign_in_path
          end
        end
      end
    end
  ensure
    ENV["XAI_API_KEY"] = old_key
  end
end
