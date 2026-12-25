require "minitest/autorun"
require_relative "../../../app/services/guided_discovery/plan"
require_relative "../../../app/services/guided_discovery/quality"
require_relative "../../../app/services/guided_discovery/answer_sources"
require_relative "../../../app/services/guided_discovery/gap_planner"
require_relative "../../../app/services/guided_discovery/evidence_review"
require_relative "../../../app/services/guided_discovery/adaptive_plan"
require_relative "../../../app/services/guided_discovery/adaptive_context"
require_relative "../../../app/services/guided_discovery/adaptive_evidence_context"

class GuidedDiscoveryAdaptivePlanTest < Minitest::Test
  Plan = GuidedDiscovery::AdaptivePlan
  Legacy = GuidedDiscovery::Plan
  DIGEST = "a" * 64

  def legacy
    old = Legacy.append(Legacy.empty(locale: "en"), proposal: { "questions" => [
      { "text" => "What work do you perform?", "multiple" => false, "options" => ["Portraits", "Tailoring"], "source_ids" => [] },
      { "text" => "How long have you worked?", "multiple" => false, "options" => ["Five years", "Two years"], "source_ids" => [] }
    ] }, source_ids: [])
    old = Legacy.answer(old, question_id: "Q-1", selected: ["O-1"], note: "")
    Legacy.answer(old, question_id: "Q-2", selected: ["O-1"], note: "")
  end

  def sources(plan)
    Plan.legacy_sources(plan, source_digest: DIGEST)
  end

  def projection(plan)
    Plan.projection(plan, sources: sources(plan), source_revision: 5, source_digest: DIGEST)
  end

  def candidate(criterion, value, ids)
    { "criterion_id" => criterion, "proposed_state" => "confirmed", "value" => value, "reason" => nil, "source_ids" => ids }
  end

  def accept(plan, candidates)
    draft = Plan.draft(plan, candidates: candidates, sources: sources(plan),
      source_revision: 5, source_digest: DIGEST, revision_digest: "b" * 64)
    Plan.apply_review(plan, draft: draft, sources: sources(plan), expected_digest: draft.fetch("digest"),
      actor_id: 7, decisions: draft.fetch("candidates").to_h { |row| [row.fetch("id"), "accept"] })
  end

  def proposal(plan, count: 1, refs: [])
    targets = projection(plan).dig("planning", "targets").first(count)
    { "questions" => targets.each_with_index.map do |target, index|
      { "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
        "text" => "Professional question #{plan.fetch("next_id")}-#{index}?",
        "multiple" => false, "options" => ["First", "Second"], "source_ids" => refs }
    end }
  end

  def append(plan, batch)
    Plan.append(plan, proposal: batch, sources: sources(plan), source_revision: 5, source_digest: DIGEST)
  end



  def test_typed_capability_cardinality_and_conditions_survive_adaptive_plan_answer
    adaptive = Plan.start(legacy: legacy, locale: "en")
    service_id = "E-#{'e' * 64}"
    attempt_key = "f" * 64
    id = "Q-#{adaptive.fetch("next_id")}"
    card = {
      "id" => id, "criterion_id" => "services:service:#{service_id}:capability_refs",
      "attempt_key" => attempt_key, "text" => "Which capabilities belong to this service?",
      "multiple" => false,
      "options" => [{ "id" => "O-1", "label" => "Rails" }, { "id" => "O-2", "label" => "Vue" }],
      "source_ids" => [], "answer_sources" => {}
    }
    adaptive = adaptive.merge("questions" => adaptive.fetch("questions") + [card],
      "next_id" => adaptive.fetch("next_id") + 1, "attempted_keys" => [attempt_key])

    answered = Plan.answer(adaptive, question_id: id, selected: %w[O-1 O-2], note: "",
      conditions: { "O-1" => "Requires client-provided assets", "O-2" => "Requires API access" })

    assert_equal false, answered.fetch("questions").last.fetch("multiple")
    assert_equal %w[O-1 O-2], answered.dig("answers", id, "selected")
    assert_equal({ "O-1" => "Requires client-provided assets", "O-2" => "Requires API access" },
      answered.dig("answers", id, "conditions", "values"))
  end

  def test_transition_preserves_legacy_and_never_confirms_automatically
    old = legacy.merge("generation_complete" => true)
    plan = Plan.start(legacy: old, locale: "en")
    assert_equal "guided_discovery_v2", plan.fetch("version")
    assert_equal old.fetch("answers"), plan.fetch("answers")
    assert_equal old.fetch("questions"), plan.fetch("questions")
    assert_equal old.fetch("next_id"), plan.fetch("next_id")
    assert_equal 0.0, projection(plan).dig("quality", "quality_percent")
    refute Plan.progress(plan).fetch("generation_complete")
    assert_equal "next_action", projection(plan).dig("planning", "state")
  end

  def test_discussion_is_adaptive_classified_unresolved_and_never_positive_evidence
    original = Plan.start(legacy: legacy, locale: "en")
    assert_raises(Plan::Invalid) { Plan.answer(original, question_id: "Q-1", selected: ["discuss"], note: "") }
    plan = append(original, proposal(original))
    card = plan.fetch("questions").last
    id = card.fetch("id")
    assert_raises(Plan::Invalid) { Plan.answer(plan, question_id: id, selected: %w[O-1 discuss], note: "") }
    discussed = Plan.answer(plan, question_id: id, selected: ["discuss"], note: "Agree scope first")
    assert_equal ["discuss"], discussed.dig("answers", id, "selected")
    assert_equal 1, Plan.progress(discussed).fetch("unresolved")
    assert_equal "discuss", sources(discussed).dig(id, "disposition")
    assert_equal "client_discussion_pending", sources(discussed).dig(id, "status")
    assert_empty sources(discussed).dig(id, "selected_labels")
    assert_equal 0.0, projection(discussed).dig("quality", "quality_percent")
    assert_equal discussed, Plan.answer(discussed, question_id: id, selected: ["discuss"], note: "Agree scope first")
    error = assert_raises(GuidedDiscovery::EvidenceReview::Invalid) do
      Plan.draft(discussed, candidates: [candidate(card.fetch("criterion_id"), ["Invented agreement"], [id])],
        sources: sources(discussed), source_revision: 5, source_digest: DIGEST, revision_digest: "b" * 64)
    end
    assert_equal "Unresolved answer cannot support a declaration", error.message
    assert_raises(Plan::Invalid) do
      Plan.register(discussed, declarations: [{ "kind" => "skill", "label" => "Invented", "source_ids" => [id] }],
        sources: sources(discussed))
    end
    corrected = Plan.answer(discussed, question_id: id, selected: ["O-1"], note: "")
    assert_equal 0, Plan.progress(corrected).fetch("unresolved")
    assert_equal "selected", sources(corrected).dig(id, "disposition")
    refute_equal sources(discussed).dig(id, "digest"), sources(corrected).dig(id, "digest")
    assert_equal ["discuss"], discussed.dig("answers", id, "selected")
    refute plan.fetch("answers").key?(id)
  end

  def test_per_choice_conditions_preserve_selected_identity_and_block_affirmative_evidence
    original = Plan.start(legacy: legacy, locale: "en")
    batch = proposal(original)
    batch.fetch("questions").first["multiple"] = true
    plan = append(original, batch)
    card = plan.fetch("questions").last
    id = card.fetch("id")
    conditional = Plan.answer(plan, question_id: id, selected: %w[O-1 O-2], note: "",
      conditions: { "O-1" => "  If the client provides assets  " })
    assert_equal %w[O-1 O-2], conditional.dig("answers", id, "selected")
    assert_equal({ "O-1" => "If the client provides assets" }, conditional.dig("answers", id, "conditions", "values"))
    assert_equal 1, Plan.progress(conditional).fetch("unresolved")
    source = sources(conditional).fetch(id)
    assert_equal "conditional", source.fetch("disposition")
    assert_equal "choice_condition_pending", source.fetch("status")
    assert_equal ["O-1"], source.fetch("choice_conditions").map { |row| row.fetch("option_id") }
    assert_equal "owner_self_report", source.fetch("choice_conditions").first.fetch("provenance")
    assert_equal 0.0, projection(conditional).dig("quality", "quality_percent")
    assert_equal conditional, Plan.answer(conditional, question_id: id, selected: %w[O-1 O-2], note: "")
    assert_equal conditional, Plan.answer(conditional, question_id: id, selected: %w[O-1 O-2], note: "",
      conditions: { "O-1" => "If the client provides assets" })
    error = assert_raises(GuidedDiscovery::EvidenceReview::Invalid) do
      Plan.draft(conditional, candidates: [candidate(card.fetch("criterion_id"), ["Invented agreement"], [id])],
        sources: sources(conditional), source_revision: 5, source_digest: DIGEST, revision_digest: "b" * 64)
    end
    assert_equal "Unresolved answer cannot support a declaration", error.message
    assert_raises(Plan::Invalid) do
      Plan.register(conditional, declarations: [{ "kind" => "skill", "label" => "Invented", "source_ids" => [id] }],
        sources: sources(conditional))
    end
    [{ "O-3" => "unknown option" }, { "O-2" => "unselected" }, { "O-1" => ["nested"] },
      { "O-1" => "x" * 201 }, { "O-1" => "bad\u0000text" }].each do |invalid|
      assert_raises(Plan::Invalid) do
        Plan.answer(plan, question_id: id, selected: ["O-1"], note: "", conditions: invalid)
      end
    end
    assert_raises(Plan::Invalid) do
      Plan.answer(plan, question_id: id, selected: ["discuss"], note: "", conditions: { "O-1" => "not selected" })
    end
    assert_raises(Plan::Invalid) do
      Plan.answer(original, question_id: "Q-1", selected: ["O-1"], note: "", conditions: { "O-1" => "legacy" })
    end
    cleared = Plan.answer(conditional, question_id: id, selected: %w[O-1 O-2], note: "", conditions: { "O-1" => "" })
    refute cleared.dig("answers", id).key?("conditions")
    assert_equal "selected", sources(cleared).dig(id, "disposition")
    refute_equal source.fetch("digest"), sources(cleared).dig(id, "digest")
    removed = Plan.answer(conditional, question_id: id, selected: ["O-2"], note: "")
    refute removed.dig("answers", id).key?("conditions")
    assert_equal 0, Plan.progress(removed).fetch("unresolved")
    assert_equal "If the client provides assets", conditional.dig("answers", id, "conditions", "values", "O-1")
    refute plan.fetch("answers").key?(id)
  end

  def test_explicit_review_and_revocation_preserve_other_facts
    plan = Plan.start(legacy: legacy, locale: "en")
    confirmed = accept(plan, [candidate("identity:activities", ["Portrait photography"], ["Q-1"]),
      candidate("identity:experience", "Five years", ["Q-2"])])
    assert_equal 2, projection(confirmed).dig("quality", "rubrics", "identity", "earned")
    changed = Plan.answer(confirmed, question_id: "Q-1", selected: ["O-2"], note: "")
    result = projection(changed)
    assert_equal 1, result.dig("quality", "rubrics", "identity", "earned")
    assert_equal "stale", result.fetch("facts").find { |fact| fact["criterion_id"] == "identity:activities" }.fetch("state")
    id = changed.fetch("reviews").find { |_, row| row.dig("fact", "criterion_id") == "identity:activities" }.first
    revoked = Plan.revoke(changed, candidate_id: id, actor_id: 7)
    assert_equal "reject", revoked.dig("reviews", id, "decision")
    assert_nil revoked.dig("reviews", id, "fact")
    assert_equal 1, projection(revoked).fetch("facts").size
    assert_equal 2, projection(confirmed).fetch("facts").size
  end

  def test_inventory_growth_is_not_a_total_card_or_value_limit
    plan = Plan.start(legacy: legacy, locale: "en")
    110.times.each_slice(20) do |batch|
      plan = Plan.register(plan, declarations: batch.map { |i|
        { "kind" => "skill", "label" => "Skill #{i}", "source_ids" => ["Q-1"] }
      }, sources: sources(plan))
    end
    ids = plan.fetch("entities").map { |entity| entity.fetch("id") }
    assert_equal 110, ids.uniq.size
    assert_operator JSON.generate(ids).bytesize, :>, 4096
    plan = accept(plan, [candidate("hard_skills:skill_inventory", ids, ["Q-1"])])
    assert_equal 1, projection(plan).dig("quality", "rubrics", "hard_skills", "earned")
    assert_equal 881, projection(plan).dig("quality", "rubrics", "hard_skills", "possible")
    18.times do
      plan = append(plan, proposal(plan, count: 6))
      plan.fetch("questions").reject { |card| plan.fetch("answers").key?(card.fetch("id")) }.each do |card|
        plan = Plan.answer(plan, question_id: card.fetch("id"), selected: ["O-1"], note: "")
      end
    end
    assert_equal 110, Plan.progress(plan).fetch("answered")
    assert_operator plan.fetch("next_id"), :>, 100
    refute Plan.progress(plan).fetch("capacity_exhausted")
    refute projection(plan).dig("quality", "data_complete")
  end

  def test_empty_output_records_attempts_without_completion_and_rejects_unknown_targets
    plan = Plan.start(legacy: legacy, locale: "en")
    bad = proposal(plan)
    bad.fetch("questions").first["criterion_id"] = "fake:gap"
    assert_raises(Plan::Invalid) { append(plan, bad) }
    initial = projection(plan).dig("planning", "targets").map { |target| target.fetch("attempt_key") }
    next_plan = append(plan, { "questions" => [] })
    assert_equal initial.sort, next_plan.fetch("attempted_keys").sort
    refute projection(next_plan).dig("quality", "data_complete")
    assert_equal 2, Plan.progress(next_plan).fetch("total")
    assert_empty initial & projection(next_plan).dig("planning", "targets").map { |target| target.fetch("attempt_key") }
  end

  def test_changed_answer_invalidates_only_dependent_card
    plan = Plan.start(legacy: legacy, locale: "en")
    plan = append(plan, proposal(plan, refs: ["Q-1"]))
    card = plan.fetch("questions").last
    plan = Plan.answer(plan, question_id: card.fetch("id"), selected: ["O-1"], note: "")
    changed = Plan.answer(plan, question_id: "Q-1", selected: ["O-2"], note: "")
    assert_equal %w[Q-1 Q-2], changed.fetch("questions").map { |row| row.fetch("id") }
    refute_includes changed.fetch("answers"), card.fetch("id")
    refute_includes changed.fetch("attempted_keys"), card.fetch("attempt_key")
    assert_equal plan.fetch("next_id"), changed.fetch("next_id")
  end

  def test_new_skill_adds_eight_material_checks_without_erasing_existing_evidence
    plan = professional_fixture
    plan = Plan.register(plan, declarations: [
      { "kind" => "skill", "label" => "Rails booking workflow", "source_ids" => ["Q-1"] }
    ], sources: sources(plan))
    first = plan.fetch("entities").first.fetch("id")
    level = "hard_skills:skill:#{first}:level"
    plan = accept(plan, [candidate("hard_skills:skill_inventory", [first], ["Q-1"]),
      candidate(level, "independent", ["Q-1"])])
    plan, card = answer_target(plan, "hard_skills:skill:#{first}:autonomy",
      text: "Who is responsible for implementing a Rails booking workflow?")
    before = projection(plan)
    grown = Plan.register(plan, declarations: [
      { "kind" => "skill", "label" => "Portrait lighting", "source_ids" => ["Q-2"] }
    ], sources: sources(plan))
    second = grown.fetch("entities").find { |entity| entity.fetch("id") != first }.fetch("id")
    after = projection(grown)
    new_checks = after.dig("quality", "checks").map { |check| check.fetch("id") } -
      before.dig("quality", "checks").map { |check| check.fetch("id") }
    assert_equal %w[autonomy complexity evidence level limits methods recency willingness].map { |field|
      "hard_skills:skill:#{second}:#{field}"
    }, new_checks.sort
    assert_equal before.dig("quality", "rubrics", "hard_skills", "possible") + 8,
      after.dig("quality", "rubrics", "hard_skills", "possible")
    assert_equal "invalid", after.dig("quality", "checks").find { |check| check.fetch("id") == "hard_skills:skill_inventory" }.fetch("status")
    assert_equal "satisfied", after.dig("quality", "checks").find { |check| check.fetch("id") == level }.fetch("status")
    assert_equal plan.fetch("answers"), grown.fetch("answers")
    assert_includes grown.fetch("questions"), card
    assert_equal plan.fetch("reviews"), grown.fetch("reviews")
    refute after.dig("quality", "data_complete")
  end

  def test_growth_keeps_completed_attempts_scoped_and_reopens_only_for_material_new_evidence
    plan = Plan.register(professional_fixture, declarations: [
      { "kind" => "skill", "label" => "Rails booking workflow", "source_ids" => ["Q-1"] }
    ], sources: sources(professional_fixture))
    first = plan.fetch("entities").first.fetch("id")
    old_criterion = "hard_skills:skill:#{first}:autonomy"
    plan = accept(plan, [candidate("hard_skills:skill_inventory", [first], ["Q-1"])])
    plan, old_card = answer_target(plan, old_criterion, text: "Who implements booking conflict handling?")
    assert_equal GuidedDiscovery::GapPlanner::SKILL_ITERATION_VERSION, plan.fetch("skill_iteration_version")
    grown = Plan.register(plan, declarations: [
      { "kind" => "skill", "label" => "Portrait lighting", "source_ids" => ["Q-2"] }
    ], sources: sources(plan))
    second = grown.fetch("entities").find { |entity| entity.fetch("id") != first }.fetch("id")
    waiting = projection(grown).dig("planning", "blocked").find { |row| row["criterion_id"] == old_criterion }
    assert_equal "prerequisites", waiting.fetch("reason")
    reviewed = review_expanded_inventory(grown, [first, second])
    blocked = projection(reviewed).dig("planning", "blocked").find { |row| row["criterion_id"] == old_criterion }
    assert_equal "no_new_information", blocked.fetch("reason")
    assert_includes reviewed.fetch("questions"), old_card
    assert_equal plan.dig("answers", old_card.fetch("id")), reviewed.dig("answers", old_card.fetch("id"))
    assert_equal sources(plan).fetch(old_card.fetch("id")), sources(reviewed).fetch(old_card.fetch("id"))
    reviewed, portrait_card = answer_target(reviewed, "hard_skills:skill:#{second}:autonomy",
      text: "Who chooses light modifiers for a portrait session?")
    assert_includes reviewed.fetch("questions"), portrait_card
    assert_equal "no_new_information", projection(reviewed).dig("planning", "blocked")
      .find { |row| row["criterion_id"] == old_criterion }.fetch("reason")
    # Reviewed evidence about Rails, not the other occupation, justifies a
    # different follow-up. The original saved answer stays available.
    deepened = accept(reviewed, [candidate("hard_skills:skill:#{first}:level", "independent", ["Q-1"])])
    followup = seek_target(deepened, old_criterion)
    target = projection(followup).dig("planning", "targets").find { |row| row["criterion_id"] == old_criterion }
    refute_equal old_card.fetch("attempt_key"), target.fetch("attempt_key")
    assert_equal reviewed.dig("answers", old_card.fetch("id")), deepened.dig("answers", old_card.fetch("id"))
  end

  def test_legacy_attempt_aliases_are_carried_before_inventory_growth_without_rewriting_predecessor
    initial = professional_fixture
    current = Plan.register(initial, declarations: [
      { "kind" => "skill", "label" => "Rails booking workflow", "source_ids" => ["Q-1"] }
    ], sources: sources(initial))
    first = current.fetch("entities").first.fetch("id")
    criterion = "hard_skills:skill:#{first}:autonomy"
    current = accept(current, [candidate("hard_skills:skill_inventory", [first], ["Q-1"])])
    # Reconstruct a valid immutable v1 state and use its actual planner keys
    # to simulate already-recorded empty rounds without running new code.
    old = current.reject { |key, _| %w[skill_iteration_version attempt_scope_aliases].include?(key) }
    loop do
      batch = projection(old).dig("planning", "targets")
      refute_empty batch
      old = old.merge("attempted_keys" => (old.fetch("attempted_keys") + batch.map { |row| row.fetch("attempt_key") }).uniq)
      break if batch.any? { |row| row.fetch("criterion_id") == criterion }
    end
    old_projection = projection(old)
    old_digest = Legacy.digest(old)
    assert_equal "no_new_information", old_projection.dig("planning", "blocked").find { |row| row["criterion_id"] == criterion }.fetch("reason")
    grown = Plan.register(old, declarations: [
      { "kind" => "skill", "label" => "Portrait lighting", "source_ids" => ["Q-2"] }
    ], sources: sources(old))
    refute_empty grown.fetch("attempt_scope_aliases")
    assert_equal old.fetch("attempted_keys"), grown.fetch("attempted_keys")
    second = grown.fetch("entities").find { |entity| entity.fetch("id") != first }.fetch("id")
    reviewed = review_expanded_inventory(grown, [first, second])
    assert_equal "no_new_information", projection(reviewed).dig("planning", "blocked")
      .find { |row| row["criterion_id"] == criterion }.fetch("reason")
    assert_equal old_digest, Legacy.digest(old)
    assert_equal old_projection, projection(old)
    refute old.key?("skill_iteration_version")
    seek_target(reviewed, "hard_skills:skill:#{second}:autonomy")
  end

  def review_expanded_inventory(plan, ids)
    answered, card = answer_target(plan, "hard_skills:skill_inventory",
      text: "Which additional professional skills are part of your work?",
      options: ["Portrait lighting", "No additional skills"])
    draft = Plan.inventory_draft(answered, kind: "skill", entity_ids: ids,
      question_ids: [card.fetch("id")], sources: sources(answered),
      source_revision: 5, source_digest: DIGEST, revision_digest: "b" * 64)
    Plan.confirm_inventory(answered, draft: draft, sources: sources(answered),
      expected_digest: draft.fetch("digest"), actor_id: 7)
  end

  def test_entity_specific_cards_bind_their_own_sources_even_without_provider_citations
    plan = professional_fixture
    plan = Plan.register(plan, declarations: [
      { "kind" => "skill", "label" => "Rails booking workflow", "source_ids" => ["Q-1"] },
      { "kind" => "skill", "label" => "Portrait lighting", "source_ids" => ["Q-2"] },
      { "kind" => "profession", "label" => "Photographer", "source_ids" => ["Q-2"] }
    ], sources: sources(plan))
    rails = plan.fetch("entities").find { |entity| entity.fetch("label") == "Rails booking workflow" }.fetch("id")
    lighting = plan.fetch("entities").find { |entity| entity.fetch("label") == "Portrait lighting" }.fetch("id")
    photographer = plan.fetch("entities").find { |entity| entity.fetch("kind") == "profession" }.fetch("id")
    plan = accept(plan, [candidate("hard_skills:skill_inventory", [rails, lighting], ["Q-1", "Q-2"]),
      candidate("identity:professions", [photographer], ["Q-2"])])
    plan, rails_card = answer_target(plan, "hard_skills:skill:#{rails}:autonomy",
      text: "Who is responsible for implementing a Rails booking workflow?")
    plan, lighting_card = answer_target(plan, "hard_skills:skill:#{lighting}:autonomy",
      text: "Who is responsible for choosing the lighting setup for a portrait?")
    plan, profession_card = answer_target(plan, "identity:profession:#{photographer}:activities",
      text: "Which portrait sessions do you personally deliver?")
    plan, descendant = answer_target(plan, "hard_skills:skill:#{rails}:complexity",
      text: "Which booking conflicts have you handled?", refs: [rails_card.fetch("id")])

    assert_empty rails_card.fetch("source_ids")
    assert_equal({ "Q-1" => Legacy.digest(plan.fetch("answers").fetch("Q-1")) }, rails_card.fetch("answer_sources"))
    [lighting_card, profession_card].each do |card|
      assert_equal({ "Q-2" => Legacy.digest(plan.fetch("answers").fetch("Q-2")) }, card.fetch("answer_sources"))
      assert_equal ["Q-2"], sources(plan).fetch(card.fetch("id")).fetch("dependencies")
    end
    assert_equal ["Q-1", rails_card.fetch("id")].sort, descendant.fetch("answer_sources").keys.sort
    changed = Plan.answer(plan, question_id: "Q-1", selected: ["O-2"], note: "")
    [rails_card, descendant].each do |card|
      refute_includes changed.fetch("questions"), card
      refute_includes changed.fetch("answers"), card.fetch("id")
      refute_includes changed.fetch("attempted_keys"), card.fetch("attempt_key")
    end
    [lighting_card, profession_card].each do |card|
      assert_includes changed.fetch("questions"), card
      assert_equal plan.fetch("answers").fetch(card.fetch("id")), changed.fetch("answers").fetch(card.fetch("id"))
      assert_equal sources(plan).fetch(card.fetch("id")), sources(changed).fetch(card.fetch("id"))
    end
    assert_equal plan.fetch("answers").fetch("Q-2"), changed.fetch("answers").fetch("Q-2")
    assert_equal plan.fetch("next_id"), changed.fetch("next_id")
    assert_equal "stale", projection(changed).dig("quality", "checks").find { |check| check.fetch("id") == "hard_skills:skill_inventory" }.fetch("status")
  end


  def test_large_profession_cards_bind_only_explicitly_selected_current_identities
    [6, 10, 20].each do |size|
      plan = professional_fixture
      declarations = (1..size).map do |number|
        { "kind" => "profession", "label" => "Specialist #{number}", "source_ids" => ["Q-1"] }
      end
      declarations << { "kind" => "skill", "label" => "Booking workflow", "source_ids" => ["Q-2"] }
      plan = Plan.register(plan, declarations: declarations, sources: sources(plan))
      roles = plan.fetch("entities").select { |row| row.fetch("kind") == "profession" }
      skill = plan.fetch("entities").find { |row| row.fetch("kind") == "skill" }.fetch("id")
      ids = roles.map { |row| row.fetch("id") }
      plan = accept(plan, [candidate("identity:professions", ids, ["Q-1"]),
        candidate("hard_skills:skill_inventory", [skill], ["Q-2"])])
      criterion = "hard_skills:skill:#{skill}:profession_refs"
      plan, card = answer_target(plan, criterion, text: "Which professions use the booking workflow?",
        options: roles.first(2).map { |row| row.fetch("label") }, multiple: true)
      assert_equal size + 1, card.fetch("options").size
      assert_equal ids, card.fetch("profession_choices").values.map { |row| row.fetch("id") }
      question = card.fetch("id")
      assert_raises(Plan::Invalid) do
        Plan.answer(plan, question_id: question, selected: ["O-#{size}", card.fetch("profession_none_option_id")], note: "")
      end
      plan = Plan.answer(plan, question_id: question, selected: ["O-1", "O-#{size}"], note: "")
      selected = [ids.first, ids.last]
      assert_equal selected.sort, Plan.selected_profession_refs(plan, question_id: question, sources: sources(plan)).sort
      assert_raises(Plan::Invalid) { accept(plan, [candidate(criterion, [ids.first], [question])]) }
      reviewed = accept(plan, [candidate(criterion, selected, [question])])
      assert_equal "satisfied", check_status(reviewed, criterion)
      rebound = Plan.register(reviewed, declarations: [
        { "kind" => "profession", "label" => roles.last.fetch("label"), "source_ids" => ["Q-2"] }
      ], sources: sources(reviewed))
      assert_equal "stale", check_status(rebound, criterion)
      assert_equal "satisfied", check_status(rebound, "hard_skills:skill_inventory")
    end
  end

  def test_profession_relations_require_exact_saved_choice_and_review_and_keep_separate_context
    plan = professional_fixture
    plan = Plan.register(plan, declarations: [
      { "kind" => "profession", "label" => "Rails developer", "source_ids" => ["Q-1"] },
      { "kind" => "profession", "label" => "Photographer", "source_ids" => ["Q-2"] },
      { "kind" => "skill", "label" => "Rails booking workflow", "source_ids" => ["Q-1"] },
      { "kind" => "skill", "label" => "Portrait lighting", "source_ids" => ["Q-2"] }
    ], sources: sources(plan))
    entities = plan.fetch("entities").to_h { |entity| [entity.fetch("label"), entity.fetch("id")] }
    rails_profession = entities.fetch("Rails developer")
    photo_profession = entities.fetch("Photographer")
    rails = entities.fetch("Rails booking workflow")
    lighting = entities.fetch("Portrait lighting")
    rails_link = "hard_skills:skill:#{rails}:profession_refs"
    photo_link = "hard_skills:skill:#{lighting}:profession_refs"
    plan = accept(plan, [candidate("identity:professions", [rails_profession, photo_profession], ["Q-1", "Q-2"]),
      candidate("hard_skills:skill_inventory", [rails, lighting], ["Q-1", "Q-2"])])
    assert_equal "missing", check_status(plan, rails_link)
    assert_equal "missing", check_status(plan, photo_link)
    refute projection(plan).dig("quality", "critical_ready")

    # Existing immutable registries without the opt-in marker preserve the
    # earlier rubric; an actual mutation, not a read, adds new coverage.
    historical = plan.merge("entities" => plan.fetch("entities").map { |entity| entity.reject { |key, _| key == "profession_link_version" } })
    original = Marshal.dump(historical)
    refute projection(historical).dig("quality", "checks").any? { |row| row.fetch("field") == "profession_refs" }
    assert_equal original, Marshal.dump(historical)
    migrated = Plan.answer(historical, question_id: "Q-2", selected: ["O-1"], note: "Studio")
    assert_equal "missing", check_status(migrated, photo_link)
    assert_equal original, Marshal.dump(historical)

    linked_plan, rails_card = answer_target(plan, rails_link, text: "Which professions use the Rails booking skill?",
      options: ["Rails developer", "Photographer"], multiple: true)
    assert_equal rails_profession, rails_card.dig("profession_choices", "O-1", "id")
    assert_equal photo_profession, rails_card.dig("profession_choices", "O-2", "id")
    assert_equal "missing", check_status(linked_plan, rails_link)
    selected = candidate(rails_link, [rails_profession], [rails_card.fetch("id")])
    assert_raises(Plan::Invalid) { accept(linked_plan, [selected.merge("value" => [photo_profession])]) }
    assert_raises(Plan::Invalid) { accept(linked_plan, [selected.merge("value" => [rails_profession, photo_profession])]) }
    assert_raises(Plan::Invalid) { accept(linked_plan, [selected.merge("source_ids" => ["Q-1"])]) }
    both = Plan.answer(linked_plan, question_id: rails_card.fetch("id"), selected: %w[O-1 O-2], note: "")
    both = accept(both, [selected.merge("value" => [rails_profession, photo_profession])])
    assert_equal "satisfied", check_status(both, rails_link)
    both_fact = projection(both).fetch("facts").find { |fact| fact.fetch("criterion_id") == rails_link }
    assert_equal [rails_profession, photo_profession].sort, both_fact.fetch("value").sort

    extraction = GuidedDiscovery::AdaptiveEvidenceContext
    args = { plan: linked_plan, sources: sources(linked_plan), source_revision: 5, source_digest: DIGEST,
      revision_digest: "b" * 64, question_ids: [rails_card.fetch("id")] }
    packet = extraction.build(**args)
    rows = JSON.parse(packet.fetch("input")).fetch("answers")
    assert_equal [{ "id" => rails_profession, "label" => "Rails developer" }], rows.first.fetch("profession_refs")
    assert_raises(GuidedDiscovery::AdaptiveEvidenceContext::Invalid) do
      extraction.preview(**args, expected_digest: packet.fetch("digest"),
        proposal: { "candidates" => [selected.merge("value" => [photo_profession])], "entities" => [] })
    end
    preview = extraction.preview(**args, expected_digest: packet.fetch("digest"),
      proposal: { "candidates" => [selected], "entities" => [] })
    assert_equal "proposed", preview.dig("projection", "facts").first.fetch("state")
    assert_equal "missing", check_status(linked_plan, rails_link)
    draft = preview.fetch("draft")
    fact_id = draft.fetch("candidates").first.fetch("id")
    confirmed = Plan.apply_review(linked_plan, draft: draft, sources: sources(linked_plan),
      expected_digest: draft.fetch("digest"), actor_id: 7, decisions: { fact_id => "accept" })
    assert_equal "satisfied", check_status(confirmed, rails_link)
    assert_equal "missing", check_status(confirmed, photo_link)

    confirmed, photo_card = answer_target(confirmed, photo_link, text: "Which professions use portrait lighting?",
      options: ["Photographer", "Rails developer"], multiple: true)
    confirmed = accept(confirmed, [candidate(photo_link, [photo_profession], [photo_card.fetch("id")])])
    assert_equal "satisfied", check_status(confirmed, photo_link)

    # Subsequent skill-depth context is scoped to the exact reviewed
    # occupation, even though two skills and occupations coexist.
    context_plan = seek_target(confirmed, "hard_skills:skill:#{rails}:autonomy")
    packet = GuidedDiscovery::AdaptiveContext.build(plan: context_plan, sources: sources(context_plan),
      source_revision: 5, source_digest: DIGEST, revision_digest: "b" * 64)
    target = JSON.parse(packet.fetch("input")).fetch("targets").find { |row| row.fetch("criterion_id") == "hard_skills:skill:#{rails}:autonomy" }
    assert_includes target.fetch("entities").map { |row| row.fetch("id") }, rails_profession
    refute_includes target.fetch("entities").map { |row| row.fetch("id") }, photo_profession
    refute_includes target.fetch("sources").map { |row| row.fetch("id") }, "Q-2"

    # Rebinding the same profession identity to another current source
    # invalidates just its link; the independent answers remain intact.
    rebound = Plan.register(confirmed, declarations: [
      { "kind" => "profession", "label" => "Rails developer", "source_ids" => [rails_card.fetch("id")] }
    ], sources: sources(confirmed))
    assert_equal "stale", check_status(rebound, rails_link)
    assert_equal "satisfied", check_status(rebound, photo_link)
    assert_equal confirmed.fetch("answers"), rebound.fetch("answers")
    assert_raises(Plan::Invalid) { accept(rebound, [selected]) }

    corrected = Plan.answer(confirmed, question_id: "Q-1", selected: ["O-2"], note: "")
    assert_equal "stale", check_status(corrected, rails_link)
    assert_equal "satisfied", check_status(corrected, photo_link)
    assert_equal confirmed.fetch("answers").fetch(photo_card.fetch("id")), corrected.fetch("answers").fetch(photo_card.fetch("id"))
  end

  def test_profession_choice_contract_rejects_invented_options_and_unresolved_selections
    plan = professional_fixture
    plan = Plan.register(plan, declarations: [
      { "kind" => "profession", "label" => "Rails developer", "source_ids" => ["Q-1"] },
      { "kind" => "skill", "label" => "Rails booking workflow", "source_ids" => ["Q-1"] }
    ], sources: sources(plan))
    ids = plan.fetch("entities").to_h { |entity| [entity.fetch("kind"), entity.fetch("id")] }
    plan = accept(plan, [candidate("identity:professions", [ids.fetch("profession")], ["Q-1"]),
      candidate("hard_skills:skill_inventory", [ids.fetch("skill")], ["Q-1"])])
    criterion = "hard_skills:skill:#{ids.fetch("skill")}:profession_refs"
    plan = seek_target(plan, criterion)
    packet = GuidedDiscovery::AdaptiveContext.build(plan: plan, sources: sources(plan),
      source_revision: 5, source_digest: DIGEST, revision_digest: "b" * 64)
    target = JSON.parse(packet.fetch("input")).fetch("targets").find { |row| row.fetch("criterion_id") == criterion }
    question = { "criterion_id" => criterion, "attempt_key" => target.fetch("attempt_key"),
      "text" => "In which listed profession do you build booking flows?", "multiple" => true,
      "options" => ["Rails developer", "Photographer"], "source_ids" => [] }
    assert_raises(GuidedDiscovery::AdaptiveContext::Invalid) do
      GuidedDiscovery::AdaptiveContext.validate_round!(packet, proposal: { "questions" => [question] })
    end
    assert_raises(Plan::Invalid) { append(plan, { "questions" => [question] }) }
    question["options"] = ["Rails developer", GuidedDiscovery::Quality::PROFESSION_NONE.fetch("en")]
    assert GuidedDiscovery::AdaptiveContext.validate_round!(packet, proposal: { "questions" => [question] })
    plan = append(plan, { "questions" => [question] })
    card = plan.fetch("questions").last
    assert_raises(Plan::Invalid) { Plan.answer(plan, question_id: card.fetch("id"), selected: %w[O-1 O-2], note: "") }
    plan = Plan.answer(plan, question_id: card.fetch("id"), selected: ["unknown"], note: "")
    value = candidate(criterion, [ids.fetch("profession")], [card.fetch("id")])
    assert_raises(Plan::Invalid) { accept(plan, [value]) }
    plan = Plan.answer(plan, question_id: card.fetch("id"), selected: ["O-2"], note: "")
    assert_raises(Plan::Invalid) { accept(plan, [value]) }
    assert_equal "missing", check_status(plan, criterion)
  end

  private

  def professional_fixture
    old = Legacy.append(Legacy.empty(locale: "en"), proposal: { "questions" => [
      { "text" => "Which booking work do you deliver?", "multiple" => false,
        "options" => ["Rails booking workflow", "No booking work"], "source_ids" => [] },
      { "text" => "Which photography work do you deliver?", "multiple" => false,
        "options" => ["Portrait lighting", "No photography work"], "source_ids" => [] }
    ] }, source_ids: [])
    %w[Q-1 Q-2].each { |id| old = Legacy.answer(old, question_id: id, selected: ["O-1"], note: "") }
    Plan.start(legacy: old, locale: "en")
  end

  def check_status(plan, criterion)
    projection(plan).dig("quality", "checks").find { |row| row.fetch("id") == criterion }.fetch("status")
  end

  def seek_target(plan, criterion)
    # Use actual server-selected rounds; exhausting unrelated targets in
    # this isolated test avoids inventing target IDs or bypassing planning.
    100.times do
      targets = projection(plan).dig("planning", "targets")
      return plan if targets.any? { |row| row.fetch("criterion_id") == criterion }
      break if targets.empty?

      plan = append(plan, { "questions" => [] })
    end
    flunk "Expected server-selected target #{criterion}"
  end

  def answer_target(plan, criterion, text:, refs: [], options: ["I deliver this independently", "I review with a specialist"], multiple: false)
    prior_attempts = plan.fetch("attempted_keys")
    plan = seek_target(plan, criterion)
    target = projection(plan).dig("planning", "targets").find { |row| row.fetch("criterion_id") == criterion }
    plan = append(plan, { "questions" => [
      { "criterion_id" => criterion, "attempt_key" => target.fetch("attempt_key"),
        "text" => text, "multiple" => multiple, "options" => options, "source_ids" => refs }
    ] })
    card = plan.fetch("questions").last
    # Remove only the synthetic empty-round attempts used to reach this
    # fixture's target; real cards retain their server-issued attempt keys.
    plan = plan.merge("attempted_keys" => (prior_attempts + [card.fetch("attempt_key")]).uniq)
    [Plan.answer(plan, question_id: card.fetch("id"), selected: ["O-1"], note: ""), card]
  end
end
