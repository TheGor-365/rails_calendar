require "minitest/autorun"
require_relative "../../../app/services/guided_discovery/plan"
require_relative "../../../app/services/guided_discovery/quality"
require_relative "../../../app/services/guided_discovery/answer_sources"
require_relative "../../../app/services/guided_discovery/gap_planner"
require_relative "../../../app/services/guided_discovery/evidence_review"
require_relative "../../../app/services/guided_discovery/adaptive_plan"
require_relative "../../../app/services/guided_discovery/adaptive_context"

class GuidedDiscoveryAdaptiveContextTest < Minitest::Test
  Context = GuidedDiscovery::AdaptiveContext
  Plan = GuidedDiscovery::AdaptivePlan
  Legacy = GuidedDiscovery::Plan
  DIGEST = "a" * 64

  def plan
    old = Legacy.append(Legacy.empty(locale: "en"), proposal: { "questions" => [
      { "text" => "Which work?", "multiple" => false, "options" => ["Photography", "Tailoring"], "source_ids" => [] },
      { "text" => "Which payment?", "multiple" => false, "options" => ["Invoice", "Cash"], "source_ids" => [] }
    ] }, source_ids: [])
    old = Legacy.answer(old, question_id: "Q-1", selected: ["O-1"], note: "Studio portraits")
    old = Legacy.answer(old, question_id: "Q-2", selected: ["O-1"], note: "Unrelated payment note")
    draft = Plan.start(legacy: old, locale: "en")
    # Simulate a previously classified V2 answer; no typed fact is asserted.
    draft.fetch("questions").last["criterion_id"] = "finance:payment"
    draft
  end

  def sources(draft)
    Plan.legacy_sources(draft, source_digest: DIGEST)
  end

  def packet(draft, rows: sources(draft), revision: 5)
    Context.build(plan: draft, sources: rows, source_revision: revision,
      source_digest: DIGEST, revision_digest: "b" * 64)
  end

  def targets(result)
    JSON.parse(result.fetch("input")).fetch("targets")
  end

  def question(target, refs)
    { "criterion_id" => target.fetch("criterion_id"), "attempt_key" => target.fetch("attempt_key"),
      "text" => "What is your professional area?", "multiple" => false,
      "options" => ["Photography", "Other"], "source_ids" => refs }
  end

  def test_bootstrap_uses_actual_labels_and_limits_unrelated_context
    draft = plan
    result = packet(draft)
    identity = targets(result).find { |target| target["criterion_id"] == "identity:professions" }
    source = identity.fetch("sources").first
    assert_equal ["Q-1"], identity.fetch("sources").map { |row| row.fetch("id") }
    assert_equal ["Photography"], source.fetch("selected_labels")
    assert_equal "Studio portraits", source.fetch("note")
    assert_equal "self_report_pending_typed_review", source.fetch("status")
    refute_includes identity.to_json, "Unrelated payment note"
    assert_equal result, packet(draft, rows: sources(draft).to_a.reverse.to_h)
    refute_equal result.fetch("digest"), packet(draft, revision: 6).fetch("digest")
    refute result.key?("plan")
  end

  def test_only_exact_presented_targets_and_sources_are_accepted
    result = packet(plan)
    identity = targets(result).find { |target| target["criterion_id"] == "identity:professions" }
    valid = question(identity, ["Q-1"])
    assert Context.validate_round!(result, proposal: { "questions" => [valid] })
    assert Context.validate_round!(result, proposal: { "questions" => [] })
    assert_raises(Context::Invalid) do
      Context.validate_round!(result, proposal: { "questions" => [valid.merge("source_ids" => ["Q-2"])] })
    end
    assert_raises(Context::Invalid) do
      Context.validate_round!(result, proposal: { "questions" => [valid.merge("criterion_id" => "finance:payment")] })
    end
    assert_raises(Context::Invalid) do
      Context.validate_round!(result, proposal: { "questions" => [valid, valid] })
    end
    assert_raises(Context::Invalid) { Context.validate_round!(result.merge("input" => "{}"), proposal: { "questions" => [] }) }
  end

  def test_large_registry_context_is_bounded_without_losing_entity_inventory
    draft = plan
    110.times.each_slice(20) do |batch|
      draft = Plan.register(draft, declarations: batch.map { |n|
        { "kind" => "skill", "label" => "Skill #{n} " + "я" * 160, "source_ids" => ["Q-1"] }
      }, sources: sources(draft))
    end
    result = packet(draft)
    inventory = targets(result).find { |target| target["criterion_id"] == "hard_skills:skill_inventory" }
    assert_equal 110, draft.fetch("entities").size
    assert_operator inventory.dig("omitted", "entities"), :>, 0
    assert_equal 110, inventory.fetch("entities").size + inventory.dig("omitted", "entities")
    assert_operator result.fetch("input").bytesize, :<=, Context::MAX_INPUT_BYTES
    assert result.fetch("input").valid_encoding?
  end

  def test_confirmed_occupation_is_shared_without_exposing_unrelated_claims
    draft = plan
    candidates = [
      { "criterion_id" => "identity:activities", "proposed_state" => "confirmed",
        "value" => ["Portrait photography"], "reason" => nil, "source_ids" => ["Q-1"] },
      { "criterion_id" => "finance:payment", "proposed_state" => "confirmed",
        "value" => "Invoice", "reason" => nil, "source_ids" => ["Q-2"] }
    ]
    review = Plan.draft(draft, candidates: candidates, sources: sources(draft),
      source_revision: 5, source_digest: DIGEST, revision_digest: "b" * 64)
    draft = Plan.apply_review(draft, draft: review, sources: sources(draft),
      expected_digest: review.fetch("digest"), actor_id: 7,
      decisions: review.fetch("candidates").to_h { |row| [row.fetch("id"), "accept"] })
    result = packet(draft)
    target = targets(result).find { |row| row["rubric"] != "identity" }
    assert target.fetch("facts").any? { |fact| fact["criterion_id"] == "identity:activities" && fact["value"] == ["Portrait photography"] }
    refute_includes target.to_json, "Unrelated payment note"
    refute target.fetch("facts").any? { |fact| fact["criterion_id"] == "finance:payment" }
    assert target.fetch("sources").any? { |source| source["id"] == "Q-1" }
    refute_includes result.fetch("input"), "actor_id"
  end

  def test_snapshot_only_projects_explicit_public_fields_and_rejects_unanswered_round
    draft = plan
    rows = sources(draft).merge("S-1" => { "kind" => "professional_context_snapshot", "active" => true,
      "digest" => "c" * 64, "facts" => { "headline" => "Owner self-report", "private_summary" => "PRIVATE_SENTINEL" } })
    result = packet(draft, rows: rows)
    assert_includes result.fetch("input"), "Owner self-report"
    refute_includes result.fetch("input"), "PRIVATE_SENTINEL"
    assert_raises(Context::Invalid) { packet(draft.merge("answers" => {}), rows: rows) }
  end
end
