require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class ProfessionalDiscoveryTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData
  Service = OwnerIntelligence::ProfessionalDiscovery

  setup do
    @owner = make_test_owner("professional-discovery-owner@example.test")
    @workspace = @owner.create_owner_workspace!
    @profile = @workspace.create_professional_profile!
    @service = Service.new(owner: @owner, profile: @profile)
  end

  def proposal
    { "questions" => [{ "text" => "Which professional fields do you work in?",
      "options" => ["Photography", "Tailoring"], "source_ids" => [], "multiple" => true }] }
  end

  test "legacy evidence context is scoped current read only and never confirms skills" do
    digest = @service.read.fetch("source_digest")
    assert_empty @service.evidence_context!(source_digest: digest, base_revision: 0).fetch("answer_sources")
    @service.append_round!(source_digest: digest, base_revision: 0, locale: "en", proposal: proposal)
    row = @service.save_answer!(source_digest: digest, base_revision: 1,
      question_id: "Q-1", selected: ["O-1"], note: "Portraits")
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count",
      "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
      context = @service.evidence_context!(source_digest: digest, base_revision: 2)
      assert_equal row.digest, context.fetch("revision_digest")
      answer = context.fetch("answer_sources").sole
      assert_equal ["Photography"], answer.fetch("selected_labels")
      assert_equal "Portraits", answer.fetch("note")
      assert_equal "legacy_owner_answer", answer.fetch("kind")
      assert_equal "self_report_pending_typed_review", answer.fetch("status")
      assert_equal context, @service.evidence_context!(source_digest: digest, base_revision: 2)
      assert_raises(Service::Conflict) { @service.evidence_context!(source_digest: digest, base_revision: 1) }
      foreign = make_test_owner("foreign-evidence@example.test")
      assert_raises(ActiveRecord::RecordNotFound) { Service.new(owner: foreign, profile: @profile) }
      client = make_test_client("client-evidence@example.test")
      assert_raises(ActiveRecord::RecordNotFound) { Service.new(owner: client, profile: @profile) }
      @profile.owner_interview_answers.create!(section_key: "A", selected_options: ["other"], notes: "Changed source")
      assert_raises(Service::Conflict) { @service.evidence_context!(source_digest: digest, base_revision: 2) }
    end
  end

  test "typed evidence review preview is owner scoped exact and read only" do
    digest = @service.read.fetch("source_digest")
    @service.append_round!(source_digest: digest, base_revision: 0, locale: "en", proposal: proposal)
    row = @service.save_answer!(source_digest: digest, base_revision: 1,
      question_id: "Q-1", selected: ["O-1"], note: "Portraits")
    candidates = [{ "criterion_id" => "identity:activities", "proposed_state" => "confirmed",
      "value" => ["Portrait photography"], "reason" => nil, "source_ids" => ["Q-1"] }]
    args = { source_digest: digest, base_revision: row.version, candidates: candidates }
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count",
      "ProfessionalContextSnapshot.count", "ServiceOffering.count", "DomainOutboxEvent.count", "ActivityEvent.count"] do
      preview = @service.preview_evidence!(**args)
      draft = preview.fetch("draft")
      assert_equal row.digest, draft.fetch("revision_digest")
      assert_equal 0.0, preview.dig("projection", "quality", "quality_percent")
      id = draft.fetch("candidates").sole.fetch("id")
      review = args.merge(expected_digest: draft.fetch("digest"), decisions: { id => "accept" })
      assert_raises(Service::Invalid) { @service.review_evidence!(**review, confirmation: false) }
      accepted = @service.review_evidence!(**review, confirmation: true)
      assert_equal @owner.id, accepted.fetch("actor_id")
      assert_equal "confirmed", accepted.fetch("facts").sole.fetch("state")
      assert_equal accepted, @service.review_evidence!(**review, confirmation: true)
      assert_equal "draft", @profile.reload.onboarding_state
      assert_raises(Service::Invalid) do
        @service.preview_evidence!(**args.merge(candidates: [candidates.first.merge("source_ids" => ["foreign"])]))
      end
      assert_raises(Service::Invalid) { @service.review_evidence!(**review.merge(expected_digest: "a" * 64), confirmation: true) }
      foreign = make_test_owner("foreign-typed-review@example.test")
      client = make_test_client("client-typed-review@example.test")
      [foreign, client].each do |actor|
        assert_raises(ActiveRecord::RecordNotFound) { Service.new(owner: actor, profile: @profile) }
      end
    end
    @service.save_answer!(source_digest: digest, base_revision: row.version,
      question_id: "Q-1", selected: ["O-2"], note: "")
    assert_raises(Service::Conflict) { @service.preview_evidence!(**args) }
    assert_equal "Portraits", row.reload.payload.dig("answers", "Q-1", "note")
  end

  test "adaptive transition and reviews persist exact owner revisions and no duplicate events" do
    digest = @service.read.fetch("source_digest")
    @service.append_round!(source_digest: digest, base_revision: 0, locale: "en", proposal: proposal)
    legacy = @service.save_answer!(source_digest: digest, base_revision: 1,
      question_id: "Q-1", selected: ["O-1"], note: "Portraits")
    transition = { source_digest: digest, base_revision: legacy.version, locale: "en", confirmation: true }
    assert_raises(Service::Invalid) { @service.start_adaptive!(**transition.merge(confirmation: false)) }
    row = nil
    assert_no_difference ["AiSpendEntry.count", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
      assert_difference ["ProfessionalDiscoveryRevision.count", "DomainOutboxEvent.count", "ActivityEvent.count"], 1 do
        row = @service.start_adaptive!(**transition)
        assert_equal row.id, @service.start_adaptive!(**transition).id
      end
      assert_equal legacy.payload.fetch("answers"), row.payload.fetch("answers")
      declaration = { source_digest: digest, base_revision: row.version, confirmation: true,
        declarations: [{ "kind" => "skill", "label" => "Portrait photography", "source_ids" => ["Q-1"] }] }
      row = @service.register_adaptive_entities!(**declaration)
      assert_equal row.id, @service.register_adaptive_entities!(**declaration).id
      skill_id = row.payload.fetch("entities").sole.fetch("id")
      candidates = [{ "criterion_id" => "hard_skills:skill_inventory", "proposed_state" => "confirmed",
        "value" => [skill_id], "reason" => nil, "source_ids" => ["Q-1"] }]
      preview = @service.preview_evidence!(source_digest: digest, base_revision: row.version, candidates: candidates)
      draft = preview.fetch("draft")
      assert_equal 0.0, preview.dig("projection", "quality", "quality_percent")
      review = { source_digest: digest, base_revision: row.version, candidates: candidates,
        expected_digest: draft.fetch("digest"), decisions: { draft.fetch("candidates").sole.fetch("id") => "accept" }, confirmation: true }
      assert_raises(Service::Invalid) { @service.save_adaptive_review!(**review.merge(expected_digest: "a" * 64)) }
      assert_difference ["ProfessionalDiscoveryRevision.count", "DomainOutboxEvent.count", "ActivityEvent.count"], 1 do
        row = @service.save_adaptive_review!(**review)
        assert_equal row.id, @service.save_adaptive_review!(**review).id
      end
      assert_equal "guided_discovery_v2", @service.read.dig("plan", "version")
      resumed = Service.new(owner: @owner.reload, profile: @profile.reload)
      context = resumed.adaptive_context!(source_digest: digest, base_revision: row.version)
      assert_equal 1, context.dig("projection", "quality", "rubrics", "hard_skills", "earned")
      assert_equal "draft", @profile.reload.onboarding_state
      assert_equal "guided_discovery_v1", legacy.reload.payload.fetch("version")
      assert_raises(Service::Conflict) { resumed.save_adaptive_review!(**review.merge(decisions: { draft.fetch("candidates").sole.fetch("id") => "reject" })) }
      assert_raises(Service::Invalid) { resumed.save_answer!(source_digest: digest, base_revision: row.version, question_id: "Q-1", selected: ["O-2"], note: "") }
      assert_raises(Service::Invalid) { resumed.generation_context!(source_digest: digest, base_revision: row.version, locale: "en") }
      assert_raises(ActiveRecord::RecordNotFound) { Service.new(owner: make_test_owner("foreign-adaptive@example.test"), profile: @profile) }
      assert_raises(ActiveRecord::RecordNotFound) { Service.new(owner: make_test_client("client-adaptive@example.test"), profile: @profile) }
    end
    @profile.owner_interview_answers.create!(section_key: "A", selected_options: ["other"], notes: "Changed source")
    assert_raises(Service::Conflict) { @service.adaptive_context!(source_digest: digest, base_revision: row.version) }
    assert_equal "stale", @service.read.fetch("state")
  end

  test "typed assessment saves once and remains self report in exact extraction context" do
    digest = @service.read.fetch("source_digest")
    row = @service.start_adaptive!(source_digest: digest, base_revision: 0, locale: "en", confirmation: true)
    binding = { source_digest: digest, base_revision: row.version }
    target = @service.adaptive_context!(**binding).dig("projection", "planning", "targets")
      .find { |candidate| candidate.fetch("criterion_id") == "hard_skills:skill_inventory" }
    assert target
    row = @service.append_adaptive_round!(**binding, proposal: { "questions" => [
      { "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which skills do you use?", "options" => ["Ruby", "Photography"], "multiple" => true, "source_ids" => [] }
    ] })
    save = { source_digest: digest, base_revision: row.version, question_id: "Q-1",
      selected: %w[O-1 O-2], note: "", assessments: { "O-1" => "advanced" } }
    prior = row
    assert_no_difference ["AiSpendEntry.count", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        assert_raises(Service::Invalid) { @service.save_adaptive_answer!(**save.merge(assessments: { "O-99" => "basic" })) }
      end
      assert_difference ["ProfessionalDiscoveryRevision.count", "DomainOutboxEvent.count", "ActivityEvent.count"], 1 do
        row = @service.save_adaptive_answer!(**save)
        assert_equal row.id, @service.save_adaptive_answer!(**save).id
      end
      assert_empty prior.reload.payload.fetch("answers")
      resumed = Service.new(owner: @owner.reload, profile: @profile.reload)
      current = { source_digest: digest, base_revision: row.version }
      assert_equal({ "O-1" => "advanced", "O-2" => nil }, resumed.read.dig("plan", "answers", "Q-1", "assessment", "values"))
      assert_equal 0.0, resumed.adaptive_context!(**current).dig("projection", "quality", "quality_percent")
      packet = resumed.adaptive_evidence_context!(**current, question_ids: ["Q-1"])
      assessments = JSON.parse(packet.fetch("input")).fetch("answers").sole.dig("answer", "choice_assessments")
      assert_equal ["advanced", nil], assessments.map { |item| item.fetch("value") }
      assert_equal ["owner_self_report"], assessments.map { |item| item.fetch("provenance") }.uniq
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        assert_equal row.id, resumed.save_adaptive_answer!(**save.merge(base_revision: row.version)).id
      end
      assert_raises(Service::Conflict) { resumed.save_adaptive_answer!(**save.merge(assessments: { "O-1" => "basic" })) }
    end
  end

  test "confidence is owner self report in exact extraction packet without quality credit" do
    digest = @service.read.fetch("source_digest")
    row = @service.start_adaptive!(source_digest: digest, base_revision: 0, locale: "en", confirmation: true)
    binding = { source_digest: digest, base_revision: row.version }
    target = @service.adaptive_context!(**binding).dig("projection", "planning", "targets")
      .find { |candidate| candidate.fetch("criterion_id") == "identity:professions" }
    assert target
    row = @service.append_adaptive_round!(**binding, proposal: { "questions" => [
      { "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Which professions describe your work?", "options" => ["Photographer", "Retoucher"], "multiple" => true, "source_ids" => [] }
    ] })
    save = { source_digest: digest, base_revision: row.version, question_id: "Q-1",
      selected: %w[O-1 O-2], note: "", assessments: { "O-1" => "confident" } }
    prior = row
    assert_no_difference ["AiSpendEntry.count", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
      assert_difference ["ProfessionalDiscoveryRevision.count", "DomainOutboxEvent.count", "ActivityEvent.count"], 1 do
        row = @service.save_adaptive_answer!(**save)
        assert_equal row.id, @service.save_adaptive_answer!(**save).id
      end
      assert_empty prior.reload.payload.fetch("answers")
      current = { source_digest: digest, base_revision: row.version }
      assert_equal 0.0, @service.adaptive_context!(**current).dig("projection", "quality", "quality_percent")
      packet = @service.adaptive_evidence_context!(**current, question_ids: ["Q-1"])
      assessments = JSON.parse(packet.fetch("input")).fetch("answers").sole.dig("answer", "choice_assessments")
      assert_equal ["confident", nil], assessments.map { |item| item.fetch("value") }
      assert_equal ["confidence"], assessments.map { |item| item.fetch("dimension") }.uniq
      assert_equal ["owner_self_report"], assessments.map { |item| item.fetch("provenance") }.uniq
      assert_equal [GuidedDiscovery::ChoiceAssessment::CONFIDENCE_VERSION], assessments.map { |item| item.fetch("version") }.uniq
      assert_no_difference "ProfessionalDiscoveryRevision.count" do
        assert_equal row.id, @service.save_adaptive_answer!(**save.merge(base_revision: row.version)).id
      end
      assert_raises(Service::Conflict) { @service.save_adaptive_answer!(**save.merge(assessments: { "O-1" => "uncertain" })) }
    end
  end

  test "adaptive provider context is current owner scoped bounded and read only" do
    digest = @service.read.fetch("source_digest")
    @service.append_round!(source_digest: digest, base_revision: 0, locale: "en", proposal: proposal)
    legacy = @service.save_answer!(source_digest: digest, base_revision: 1,
      question_id: "Q-1", selected: ["O-1"], note: "Portraits")
    row = @service.start_adaptive!(source_digest: digest, base_revision: legacy.version, locale: "en", confirmation: true)
    args = { source_digest: digest, base_revision: row.version }
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)",
      "DomainOutboxEvent.count", "ActivityEvent.count", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
      packet = @service.adaptive_provider_context!(**args)
      assert_equal row.digest, packet.fetch("revision_digest")
      assert_equal row.version, packet.fetch("source_revision")
      assert_includes packet.fetch("input"), "Photography"
      assert_includes packet.fetch("input"), "Portraits"
      assert_equal packet, @service.adaptive_provider_context!(**args)
      assert_raises(Service::Conflict) { @service.adaptive_provider_context!(**args.merge(base_revision: legacy.version)) }
      assert_raises(Service::Conflict) { @service.adaptive_provider_context!(**args.merge(source_digest: "f" * 64)) }
      foreign = make_test_owner("foreign-provider-context@example.test")
      assert_raises(ActiveRecord::RecordNotFound) { Service.new(owner: foreign, profile: @profile).adaptive_provider_context!(**args) }
    end
  end

  test "empty read is side effect free and owner revision resumes after reload" do
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "OwnerInterviewAnswer.count",
      "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
      assert_equal "empty", @service.read.fetch("state")
      assert_empty @service.read.fetch("sources")
    end
    source = @service.read.fetch("source_digest")
    first = @service.append_round!(source_digest: source, base_revision: 0, locale: "en", proposal: proposal)
    assert_equal 1, first.version
    args = { source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "Portraits" }
    assert_no_difference ["AiSpendEntry.count", "OwnerInterviewAnswer.count", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
      assert_difference "ProfessionalDiscoveryRevision.count", 1 do
        second = @service.save_answer!(**args)
        assert_equal 2, second.version
        assert_equal second.id, @service.save_answer!(**args).id
      end
    end
    resumed = Service.new(owner: @owner.reload, profile: @profile.reload).read
    assert_equal 2, resumed.fetch("revision")
    assert_equal "Portraits", resumed.dig("plan", "answers", "Q-1", "note")
    assert_equal 1, resumed.dig("progress", "answered")
    assert_equal "draft", @profile.reload.onboarding_state
    assert_empty first.reload.payload.fetch("answers")
    assert first.readonly?
    assert_raises(ActiveRecord::ReadOnlyRecord) { first.update_column(:version, 8) }
    assert_raises(ActiveRecord::ReadOnlyError) { first.destroy }
    assert_raises(Service::Conflict) { @service.save_answer!(**args.merge(selected: ["O-2"])) }
  end

  test "owner scope and fresh source enforced; no stale plan attachment" do
    foreign = make_test_owner("professional-discovery-foreign@example.test")
    client = make_test_client("professional-discovery-client@example.test")
    [foreign, client, nil].each do |actor|
      assert_raises(ActiveRecord::RecordNotFound) { Service.new(owner: actor, profile: @profile) }
    end
    source = @service.read.fetch("source_digest")
    @service.append_round!(source_digest: source, base_revision: 0, locale: "ru", proposal: proposal)
    @profile.owner_interview_answers.create!(section_key: "A", selected_options: ["other"], notes: "Old manual source")
    assert_equal "stale", @service.read.fetch("state")
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count"] do
      assert_raises(Service::Conflict) do
        @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
      end
      assert_raises(Service::Conflict) do
        @service.append_round!(source_digest: @service.read.fetch("source_digest"), base_revision: 1, locale: "ru", proposal: proposal)
      end
    end
  end

  test "refresh of stale source preserves revision history without carrying outdated answers" do
    source = @service.read.fetch("source_digest")
    @service.append_round!(source_digest: source, base_revision: 0, locale: "en", proposal: proposal)
    prior = @service.save_answer!(source_digest: source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "Portraits")
    @profile.owner_interview_answers.create!(section_key: "A", selected_options: ["other"], notes: "Changed source")
    current = @service.read
    assert_equal "stale", current.fetch("state")
    assert_no_difference ["AiSpendEntry.count", "ProfessionalContextSnapshot.count"] do
      refreshed = nil
      assert_difference "ProfessionalDiscoveryRevision.count", 1 do
        refreshed = @service.refresh_stale!(source_digest: current.fetch("source_digest"), base_revision: current.fetch("revision"))
      end
      assert_equal prior.version, refreshed.payload.fetch("supersedes_revision")
      assert_equal "Portraits", prior.reload.payload.dig("answers", "Q-1", "note")
      assert_empty refreshed.payload.fetch("answers")
      assert_empty refreshed.payload.fetch("questions")
      assert_equal 2, refreshed.payload.fetch("next_id")
      assert_raises(Service::Conflict) do
        @service.refresh_stale!(source_digest: current.fetch("source_digest"), base_revision: current.fetch("revision"))
      end
      next_round = @service.append_round!(source_digest: refreshed.source_digest, base_revision: refreshed.version,
        locale: "en", proposal: proposal)
      assert_equal "Q-2", next_round.payload.fetch("questions").sole.fetch("id")
    end
  end

  test "adaptive stale source revalidation preserves selected independent answers without refreshing old facts" do
    _, _, snapshot, = approved_profile_for(@owner)
    digest = @service.read.fetch("source_digest")
    @service.append_round!(source_digest: digest, base_revision: 0, locale: "en", proposal: proposal)
    row = @service.save_answer!(source_digest: digest, base_revision: 1,
      question_id: "Q-1", selected: ["O-1"], note: "Portraits")
    second = { "questions" => [{ "text" => "Which services depend on the approved profile?",
      "options" => ["Existing services", "No services"], "source_ids" => ["S-1"], "multiple" => false }] }
    row = @service.append_round!(source_digest: digest, base_revision: row.version, locale: "en", proposal: second)
    row = @service.save_answer!(source_digest: digest, base_revision: row.version,
      question_id: "Q-2", selected: ["O-1"], note: "")
    third = { "questions" => [{ "text" => "What follows from those services?",
      "options" => ["Support", "New work"], "source_ids" => ["Q-2"], "multiple" => false }] }
    row = @service.append_round!(source_digest: digest, base_revision: row.version, locale: "en", proposal: third)
    row = @service.save_answer!(source_digest: digest, base_revision: row.version,
      question_id: "Q-3", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: digest, base_revision: row.version, locale: "en", confirmation: true)
    candidate = { "criterion_id" => "identity:activities", "proposed_state" => "confirmed",
      "value" => ["Portrait photography"], "reason" => nil, "source_ids" => ["Q-1"] }
    draft = @service.preview_evidence!(source_digest: digest, base_revision: row.version, candidates: [candidate]).fetch("draft")
    row = @service.save_adaptive_review!(source_digest: digest, base_revision: row.version, candidates: [candidate],
      expected_digest: draft.fetch("digest"), decisions: { draft.fetch("candidates").sole.fetch("id") => "accept" }, confirmation: true)
    old_ref = @service.evidence_context!(source_digest: digest, base_revision: row.version).fetch("answer_sources").find { |source| source["id"] == "Q-1" }
    _, _, newer, = approved_profile_for(@owner, version: snapshot.version + 1)
    refute_equal snapshot.digest, newer.digest
    current = @service.read
    assert_equal "stale", current.fetch("state")
    args = { source_digest: current.fetch("source_digest"), base_revision: row.version }
    assert_no_difference ["AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)", "ProfessionalContextSnapshot.count", "ServiceOffering.count"] do
      preview = nil
      assert_no_difference ["ProfessionalDiscoveryRevision.count", "DomainOutboxEvent.count", "ActivityEvent.count"] do
        preview = @service.preview_adaptive_revalidation!(**args)
        assert_equal ["Q-1"], preview.fetch("eligible_answer_ids")
        assert_equal %w[Q-2 Q-3], preview.fetch("invalidated_answer_ids")
        assert_equal %w[Q-2 Q-3], preview.fetch("invalidated_question_ids")
        assert_equal preview, @service.preview_adaptive_revalidation!(**args)
        assert_raises(Service::Conflict) { @service.preview_adaptive_revalidation!(**args.merge(source_digest: digest)) }
        assert_raises(Service::Invalid) { @service.refresh_stale!(**args) }
        foreign = make_test_owner("foreign-revalidation@example.test")
        assert_raises(ActiveRecord::RecordNotFound) { Service.new(owner: foreign, profile: @profile) }
      end
      apply = args.merge(expected_digest: preview.fetch("digest"), retain_answer_ids: ["Q-1"], confirmation: true)
      assert_no_difference ["ProfessionalDiscoveryRevision.count", "DomainOutboxEvent.count", "ActivityEvent.count"] do
        assert_raises(Service::Invalid) { @service.revalidate_adaptive_sources!(**apply.merge(confirmation: false)) }
        assert_raises(Service::Conflict) { @service.revalidate_adaptive_sources!(**apply.merge(expected_digest: "a" * 64)) }
        assert_raises(Service::Invalid) { @service.revalidate_adaptive_sources!(**apply.merge(retain_answer_ids: ["Q-2"])) }
      end
      refreshed = nil
      assert_difference ["ProfessionalDiscoveryRevision.count", "DomainOutboxEvent.count", "ActivityEvent.count"], 1 do
        refreshed = @service.revalidate_adaptive_sources!(**apply)
        assert_equal refreshed.id, @service.revalidate_adaptive_sources!(**apply).id
      end
      assert_equal row.version, refreshed.payload.fetch("supersedes_revision")
      assert_equal 4, refreshed.payload.fetch("next_id")
      assert_equal ["Q-1"], refreshed.payload.fetch("answers").keys
      assert_equal "Portraits", refreshed.payload.dig("answers", "Q-1", "note")
      assert_equal row.payload.fetch("reviews"), refreshed.payload.fetch("reviews")
      assert_equal %w[Q-1 Q-2 Q-3], row.reload.payload.fetch("answers").keys.sort
      fresh_args = { source_digest: refreshed.source_digest, base_revision: refreshed.version }
      new_ref = @service.evidence_context!(**fresh_args).fetch("answer_sources").sole
      refute_equal old_ref.fetch("digest"), new_ref.fetch("digest")
      context = @service.adaptive_context!(**fresh_args)
      check = context.dig("projection", "quality", "checks").find { |item| item["id"] == "identity:activities" }
      assert_equal "stale", check.fetch("status")
      assert_equal "confirmed", row.payload.fetch("reviews").values.sole.dig("fact", "state")
      assert_raises(Service::Conflict) { @service.revalidate_adaptive_sources!(**apply.merge(retain_answer_ids: [])) }
    end
  end

  test "adaptive assortment is current owner scoped read only and does not create services" do
    digest = @service.read.fetch("source_digest")
    @service.append_round!(source_digest: digest, base_revision: 0, locale: "en", proposal: proposal)
    row = @service.save_answer!(source_digest: digest, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: digest, base_revision: row.version, locale: "en", confirmation: true)
    row = @service.register_adaptive_entities!(source_digest: digest, base_revision: row.version,
      declarations: [{ "kind" => "service", "label" => "Portrait session", "source_ids" => ["Q-1"] }], confirmation: true)
    args = { source_digest: digest, base_revision: row.version }
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)",
      "ServiceOffering.count", "ProfessionalContextSnapshot.count", "DomainOutboxEvent.count", "ActivityEvent.count"] do
      candidate = @service.adaptive_assortment!(**args)
      assert_equal row.digest, candidate.fetch("revision_digest")
      assert_equal "evaluate_first", candidate.fetch("services").sole.fetch("mode")
      assert_equal "Portrait session", candidate.fetch("services").sole.fetch("label")
      assert_equal candidate, @service.adaptive_assortment!(**args)
      refute candidate.fetch("publication_allowed")
      assert_raises(Service::Conflict) { @service.adaptive_assortment!(**args.merge(base_revision: row.version - 1)) }
      foreign = make_test_owner("foreign-assortment@example.test")
      assert_raises(ActiveRecord::RecordNotFound) { Service.new(owner: foreign, profile: @profile) }
    end
    @profile.owner_interview_answers.create!(section_key: "A", selected_options: ["other"], notes: "Changed source")
    assert_raises(Service::Conflict) { @service.adaptive_assortment!(**args) }
  end

  test "opportunity context and preview are current owner scoped and read only" do
    digest = @service.read.fetch("source_digest")
    @service.append_round!(source_digest: digest, base_revision: 0, locale: "en", proposal: proposal)
    legacy = @service.save_answer!(source_digest: digest, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: digest, base_revision: legacy.version, locale: "en", confirmation: true)
    row = @service.register_adaptive_entities!(source_digest: digest, base_revision: row.version,
      declarations: [{ "kind" => "skill", "label" => "Portrait lighting", "source_ids" => ["Q-1"] }], confirmation: true)
    skill = row.payload.fetch("entities").sole.fetch("id")
    prefix = "hard_skills:skill:#{skill}:"
    candidates = { "level" => "independent", "autonomy" => "independent", "willingness" => "actively_offer" }.map do |field, value|
      { "criterion_id" => prefix + field, "proposed_state" => "confirmed", "value" => value, "reason" => nil, "source_ids" => ["Q-1"] }
    end
    draft = @service.preview_evidence!(source_digest: digest, base_revision: row.version, candidates: candidates).fetch("draft")
    row = @service.save_adaptive_review!(source_digest: digest, base_revision: row.version, candidates: candidates,
      expected_digest: draft.fetch("digest"), decisions: draft.fetch("candidates").to_h { |candidate| [candidate.fetch("id"), "accept"] }, confirmation: true)
    args = { source_digest: digest, base_revision: row.version, skill_ids: [skill] }
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)",
      "ServiceOffering.count", "ProfessionalContextSnapshot.count", "DomainOutboxEvent.count", "ActivityEvent.count"] do
      packet = @service.adaptive_opportunity_context!(**args)
      assert_equal row.digest, packet.fetch("revision_digest")
      assert_equal "no_change", @service.preview_adaptive_opportunities!(**args, expected_digest: packet.fetch("digest"),
        proposal: { "services" => [] }).fetch("state")
      assert_raises(Service::Conflict) { @service.adaptive_opportunity_context!(**args.merge(base_revision: row.version - 1)) }
      assert_raises(Service::Invalid) { @service.preview_adaptive_opportunities!(**args, expected_digest: "f" * 64,
        proposal: { "services" => [] }) }
      assert_raises(ActiveRecord::RecordNotFound) { Service.new(owner: make_test_owner("foreign-opportunity@example.test"), profile: @profile) }
      assert_raises(ActiveRecord::RecordNotFound) { Service.new(owner: make_test_client("client-opportunity@example.test"), profile: @profile) }
    end
    @profile.owner_interview_answers.create!(section_key: "A", selected_options: ["other"], notes: "Changed source")
    assert_raises(Service::Conflict) { @service.adaptive_opportunity_context!(**args) }
  end

  test "portfolio FAQ review is private current owner scoped and read only" do
    digest = @service.read.fetch("source_digest")
    @service.append_round!(source_digest: digest, base_revision: 0, locale: "en", proposal: proposal)
    row = @service.save_answer!(source_digest: digest, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "")
    row = @service.start_adaptive!(source_digest: digest, base_revision: row.version, locale: "en", confirmation: true)
    row = @service.register_adaptive_entities!(source_digest: digest, base_revision: row.version,
      declarations: [{ "kind" => "case", "label" => "Practice portrait", "source_ids" => ["Q-1"] }], confirmation: true)
    id = row.payload.fetch("entities").sole.fetch("id")
    args = { source_digest: digest, base_revision: row.version, case_ids: [id], service_ids: [], policy_ids: [] }
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "AiSpendEntry.count", "IntakeAiQuota.sum(:call_count)",
      "ProfessionalContextSnapshot.count", "ServiceOffering.count", "DomainOutboxEvent.count", "ActivityEvent.count"] do
      packet = @service.adaptive_portfolio_faq_context!(**args)
      result = @service.preview_adaptive_portfolio_faq!(**args, expected_digest: packet.fetch("digest"),
        proposal: { "case_ids" => [id], "faq" => [] })
      assert_equal "evidence_gap", result.fetch("cases").sole.fetch("state")
      refute result.fetch("publication_allowed")
      assert_raises(Service::Conflict) { @service.adaptive_portfolio_faq_context!(**args.merge(base_revision: row.version - 1)) }
      assert_raises(Service::Invalid) { @service.preview_adaptive_portfolio_faq!(**args, expected_digest: "f" * 64,
        proposal: { "case_ids" => [id], "faq" => [] }) }
      assert_raises(ActiveRecord::RecordNotFound) { Service.new(owner: make_test_owner("foreign-portfolio-faq@example.test"), profile: @profile) }
      assert_raises(ActiveRecord::RecordNotFound) { Service.new(owner: make_test_client("client-portfolio-faq@example.test"), profile: @profile) }
    end
    @profile.owner_interview_answers.create!(section_key: "A", selected_options: ["other"], notes: "Changed source")
    assert_raises(Service::Conflict) { @service.adaptive_portfolio_faq_context!(**args) }
  end

  test "approved facts are scoped self-reports without private summary" do
    _, _, snapshot, = approved_profile_for(@owner)
    context = @service.read
    source = context.fetch("sources").sole
    assert_equal "owner_self_reported", source.fetch("status")
    assert_equal snapshot.version, source.fetch("revision")
    refute_includes context.to_json, snapshot.payload.fetch("private_summary")
    candidate = proposal
    candidate["questions"].first["source_ids"] = ["S-1"]
    row = @service.append_round!(source_digest: context.fetch("source_digest"),
      base_revision: 0, locale: "en", proposal: candidate)
    assert_equal 1, row.version
    assert_equal snapshot.id, row.payload.fetch("source_manifest").sole.fetch("record_id")
    assert_equal snapshot.digest, row.payload.fetch("source_manifest").sole.fetch("digest")
  end
  test "automatic extraction batches follow answer order and re-enter only changed source digests" do
    maximum = GuidedDiscovery::AdaptiveEvidenceContext::MAX_ANSWERS
    ids = (1..(maximum + 2)).map { |number| "Q-#{number}" }
    plan = {
      "questions" => ids.map { |id| { "id" => id, "criterion_id" => "identity:activities" } },
      "answers" => ids.to_h { |id| [id, { "selected" => ["O-1"], "note" => "" }] },
      "extraction_reviews" => { "old-batch" => { "answer_refs" =>
        ids.first(maximum).map { |id| { "id" => id, "digest" => id == "Q-1" ? "a" * 64 : "b" * 64 } } } }
    }
    sources = ids.to_h do |id|
      [id, { "active" => true, "digest" => id == "Q-1" ? "a" * 64 : "b" * 64 }]
    end

    selected = @service.send(:eligible_answer_ids, plan, sources)
    assert_equal ids.drop(maximum), selected

    sources["Q-1"] = sources.fetch("Q-1").merge("digest" => "c" * 64)
    selected = @service.send(:eligible_answer_ids, plan, sources)
    assert_equal ["Q-1", *ids.drop(maximum).first(maximum - 1)], selected

    sources["Q-7"] = sources.fetch("Q-7").merge("active" => false)
    assert_equal ["Q-1", "Q-8"], @service.send(:eligible_answer_ids, plan, sources)
  end

end
