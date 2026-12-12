require "minitest/autorun"
require_relative "../../../app/services/guided_discovery/quality"
require_relative "../../../app/services/guided_discovery/plan"
require_relative "../../../app/services/guided_discovery/gap_planner"

class GuidedDiscoveryGapPlannerTest < Minitest::Test
  Planner = GuidedDiscovery::GapPlanner
  Quality = GuidedDiscovery::Quality
  DIGEST = "a" * 64
  SOURCES = { "owner" => { "kind" => "owner_answer", "digest" => DIGEST, "active" => true } }.freeze

  def plan(facts = [], entities: [], attempted_keys: [], sources: SOURCES, revision: 3, batch_size: 6)
    Planner.plan(entities: entities, facts: facts, sources: sources,
      source_revision: revision, source_digest: DIGEST, attempted_keys: attempted_keys, batch_size: batch_size)
  end

  def fact(id, value, state: "confirmed", reason: nil)
    { "criterion_id" => id, "value" => value, "state" => state, "reason" => reason,
      "source_refs" => [{ "id" => "owner", "digest" => DIGEST }] }
  end

  def target(result, id)
    result.fetch("targets").find { |row| row.fetch("criterion_id") == id }
  end

  def test_empty_profile_prioritizes_identity_and_inventory_with_bounded_batch
    result = plan
    assert_equal "next_action", result.fetch("state")
    assert_equal 6, result.fetch("targets").size
    assert_equal "identity:professions", result.fetch("targets").first.fetch("criterion_id")
    assert target(result, "identity:professions")
    assert_equal 0.0, result.dig("quality", "quality_percent")
    assert_operator result.fetch("remaining_gaps"), :>, result.fetch("targets").size
    assert_equal result, plan
  end

  def test_discovered_skill_waits_for_inventory_then_has_stable_target
    entities = [{ "kind" => "skill", "id" => "portrait" }]
    id = "hard_skills:skill:portrait:level"
    waiting = plan([], entities: entities)
    row = waiting.fetch("blocked").find { |blocked| blocked.fetch("criterion_id") == id }
    assert_equal ["hard_skills:skill_inventory"], row.fetch("pending_ids")
    facts = [fact("hard_skills:skill_inventory", ["portrait"])]
    result = plan(facts, entities: entities)
    refute result.fetch("blocked").any? { |blocked| blocked["criterion_id"] == id }
    # Visit every eligible batch without fabricating answers.
    seen = []
    until (row = target(result, id))
      batch = result.fetch("targets")
      refute_empty batch
      seen.concat(batch.map { |item| item.fetch("attempt_key") })
      result = plan(facts, entities: entities, attempted_keys: seen)
    end
    assert_equal ["hard_skills:skill_inventory"], row.fetch("dependency_ids")
    assert_equal "ask", row.fetch("action")
  end

  def test_conflicts_and_proposals_are_not_questions_or_completion
    facts = [fact("identity:experience", "Five years"), fact("identity:experience", "Two years"),
      fact("finance:pricing", nil, state: "proposed")]
    result = plan(facts)
    first = result.fetch("targets").first
    assert_equal "identity:experience", first.fetch("criterion_id")
    assert_equal "resolve_conflict", first.fetch("action")
    assert_equal "review_candidate", target(result, "finance:pricing").fetch("action")
    refute result.dig("quality", "data_complete")
    refute result.dig("quality", "critical_ready")
  end

  def test_attempts_pause_without_false_completion_and_unrelated_edits_do_not_reopen
    base = plan
    first = base.fetch("targets").first
    key = first.fetch("attempt_key")
    seen = []
    result = base
    until result.fetch("targets").empty?
      seen.concat(result.fetch("targets").map { |item| item.fetch("attempt_key") })
      result = plan(attempted_keys: seen)
    end
    assert_equal "paused_no_progress", result.fetch("state")
    assert_operator result.fetch("remaining_gaps"), :>, 0
    refute result.dig("quality", "data_complete")
    changed = plan([fact("identity:experience", "Five years")], attempted_keys: [key], revision: 4)
    assert changed.fetch("blocked").any? { |row| row["criterion_id"] == first["criterion_id"] && row["reason"] == "no_new_information" }
    refreshed = plan([fact(first.fetch("criterion_id"), nil, state: "unknown")], attempted_keys: [key], revision: 5)
    new_target = target(refreshed, first.fetch("criterion_id"))
    refute_nil new_target
    assert_equal "clarify", new_target.fetch("action")
    refute_equal key, new_target.fetch("attempt_key")
  end

  def test_relevant_source_change_reopens_but_unchanged_replay_does_not
    id = "finance:pricing"
    facts = [fact(id, nil, state: "proposed", reason: "Quote after scope")]
    first = target(plan(facts), id)
    refute_nil first
    key = first.fetch("attempt_key")
    assert_equal first, target(plan(facts.reverse + facts, revision: 4), id)
    stale_sources = { "owner" => SOURCES.fetch("owner").merge("active" => false) }
    result = plan(facts, sources: stale_sources, attempted_keys: [key], revision: 5)
    refute_equal key, target(result, id).fetch("attempt_key")
    refute result.dig("quality", "critical_ready")
  end

  def test_more_than_one_hundred_criteria_can_be_planned_without_aggregate_limit
    entities = 110.times.map { |i| { "kind" => "skill", "id" => "skill-#{i}" } }
    facts = [fact("hard_skills:skill_inventory", entities.map { |e| e.fetch("id") })]
    result = plan(facts, entities: entities)
    seen = []
    22.times do
      batch = result.fetch("targets")
      assert_equal 6, batch.size
      seen.concat(batch.map { |target| target.fetch("attempt_key") })
      result = plan(facts, entities: entities, attempted_keys: seen)
    end
    assert_equal 132, seen.uniq.size
    assert_equal "next_action", result.fetch("state")
    assert_equal 881, result.dig("quality", "rubrics", "hard_skills", "possible")
    refute result.dig("quality", "data_complete")
  end

  def test_complete_data_requires_owner_review_not_approval
    entities = [
      { "kind" => "profession", "id" => "photographer" },
      { "kind" => "skill", "id" => "portrait" },
      { "kind" => "case", "id" => "studio" },
      { "kind" => "service", "id" => "session" }
    ]
    sources = SOURCES.merge("artifact" => { "kind" => "artifact", "digest" => DIGEST, "active" => true })
    inventory = Quality::INVENTORIES.to_h do |field, kind|
      [field, entities.select { |entity| entity.fetch("kind") == kind }.map { |entity| entity.fetch("id") }]
    end
    checks = plan([], entities: entities).dig("quality", "checks")
    facts = checks.map do |check|
      field = check.fetch("field")
      value = if inventory.key?(field)
        inventory.fetch(field)
      elsif field == "capability_refs"
        ["portrait"]
      elsif field == "level"
        "learning"
      elsif field == "autonomy"
        "ai_assisted"
      elsif field == "willingness"
        "consider"
      elsif field == "pricing"
        { "currency" => "USD", "amount_minor" => 7500, "unit" => "package" }
      elsif Quality::LIST_FIELDS.include?(field)
        ["Declared example"]
      else
        "Declared example"
      end
      row = fact(check.fetch("id"), value)
      if field == "evidence"
        row["state"] = "supported"
        row.fetch("source_refs") << { "id" => "artifact", "digest" => DIGEST }
      end
      row
    end
    result = plan(facts, entities: entities, sources: sources)
    assert_equal 100.0, result.dig("quality", "quality_percent")
    assert result.dig("quality", "data_complete")
    assert_equal "review_required", result.fetch("state")
    assert_empty result.fetch("targets")
    assert_equal 0, result.fetch("remaining_gaps")
  end

  def test_service_capability_reference_waits_for_both_inventories
    entities = [{ "kind" => "service", "id" => "session" }]
    row = plan([], entities: entities).fetch("blocked").find do |item|
      item.fetch("criterion_id") == "services:service:session:capability_refs"
    end
    assert_equal ["hard_skills:skill_inventory", "services:service_inventory"], row.fetch("pending_ids")
  end

  def test_invalid_policy_and_unknown_criterion_rejected
    assert_raises(Planner::Invalid) { plan(batch_size: 7) }
    assert_raises(Planner::Invalid) { plan(attempted_keys: ["not-a-digest"]) }
    assert_raises(Quality::Invalid) { plan([fact("foreign:criterion", "Invented")]) }
  end
end
