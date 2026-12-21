require "minitest/autorun"
require_relative "../../../app/services/guided_discovery/plan"
require_relative "../../../app/services/guided_discovery/quality"
require_relative "../../../app/services/guided_discovery/answer_sources"
require_relative "../../../app/services/guided_discovery/gap_planner"
require_relative "../../../app/services/guided_discovery/evidence_review"
require_relative "../../../app/services/guided_discovery/adaptive_plan"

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
end
