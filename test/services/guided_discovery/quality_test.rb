require "minitest/autorun"
require_relative "../../../app/services/guided_discovery/quality"

class GuidedDiscoveryQualityTest < Minitest::Test
  Quality = GuidedDiscovery::Quality
  DIGEST = "a" * 64
  SOURCE = { "answer" => { "kind" => "owner_answer", "digest" => DIGEST, "active" => true },
             "review" => { "kind" => "owner_review", "digest" => DIGEST, "active" => true },
             "artifact" => { "kind" => "artifact", "digest" => DIGEST, "active" => true } }.freeze

  def evaluate(facts = [], entities: [], sources: SOURCE)
    Quality.evaluate(entities: entities, facts: facts, sources: sources, source_revision: 3, source_digest: DIGEST)
  end

  def fact(id, value = "Declared", state: "confirmed", refs: ["answer"], reason: nil)
    { "criterion_id" => id, "state" => state, "value" => value, "reason" => reason,
      "source_refs" => refs.map { |ref| { "id" => ref, "digest" => DIGEST } } }
  end

  def status(result, id)
    result.fetch("checks").find { |c| c.fetch("id") == id }.fetch("status")
  end

  def skill(id)
    { "kind" => "skill", "id" => id }
  end

  def test_empty_profile_and_replay
    empty = evaluate
    assert_equal 0.0, empty.fetch("quality_percent")
    assert_equal 10, empty.fetch("rubrics").size
    refute empty.fetch("data_complete")
    refute empty.fetch("critical_ready")
    rows = [fact("identity:activities", ["Photography", "Tailoring"]), fact("identity:experience")]
    assert_equal 5.0, evaluate(rows).fetch("quality_percent")
    assert_equal evaluate(rows), evaluate(rows.reverse + rows)
    assert_equal 3, evaluate(rows).fetch("source_revision")
    assert_equal DIGEST, evaluate(rows).fetch("source_digest")
  end

  def test_expansion_and_level_are_not_person_rating
    rows = [fact("hard_skills:skill_inventory", ["portrait"]), fact("hard_skills:skill:portrait:level", "learning")]
    result = evaluate(rows, entities: [skill("portrait")])
    assert_equal 2, result.dig("rubrics", "hard_skills", "earned")
    assert_equal result, evaluate(rows.map { |r| r["criterion_id"].end_with?(":level") ? r.merge("value" => "advanced") : r }, entities: [skill("portrait")])
    expanded = evaluate(rows, entities: [skill("portrait"), skill("sewing")])
    assert_operator expanded.fetch("quality_percent"), :<, result.fetch("quality_percent")
    refute_equal expanded.fetch("rubric_digest"), result.fetch("rubric_digest")
    assert_equal expanded, evaluate(rows, entities: [skill("sewing"), skill("portrait"), skill("portrait")])
  end

  def test_stale_conflict_and_proposed_do_not_score
    row = fact("identity:activities", ["Developer"])
    assert_equal "contradictory", status(evaluate([row, fact("identity:activities", ["Photographer"])]), "identity:activities")
    assert_equal "stale", status(evaluate([row], sources: {}), "identity:activities")
    assert_equal "satisfied", status(evaluate([
      row.merge("state" => "stale"),
      fact("identity:activities", ["Developer"], refs: ["review"])
    ]), "identity:activities")
    assert_equal "contradictory", status(evaluate([
      row.merge("state" => "stale"),
      fact("identity:activities", ["Developer"], refs: ["review"]),
      fact("identity:activities", ["Photographer"], refs: ["review"])
    ]), "identity:activities")
    assert_equal "proposed", status(evaluate([row.merge("state" => "proposed")]), "identity:activities")
    assert_equal "unbound", status(evaluate([row.merge("source_refs" => [])]), "identity:activities")
    assert_equal "unconfirmed", status(evaluate([fact("identity:activities", ["Developer"], refs: ["artifact"])]), "identity:activities")
  end

  def test_disposition_and_provenance
    rows = [fact("finance:pricing", nil, state: "quote_only", reason: "Estimate after discovery"),
      fact("client_fit:exclusions", nil, state: "excluded", reason: "Emergency work"),
      fact("soft_skills:leadership", nil, state: "not_applicable", refs: ["review"], reason: "Solo practitioner")]
    result = evaluate(rows)
    assert_equal "satisfied", status(result, "finance:pricing")
    assert_equal "satisfied", status(result, "client_fit:exclusions")
    assert_equal "not_applicable", status(result, "soft_skills:leadership")
    assert_equal 6, result.dig("rubrics", "soft_skills", "possible")
    assert_equal "invalid", status(evaluate([rows.last.merge("source_refs" => rows.first.fetch("source_refs"))]), "soft_skills:leadership")
    assert_equal "invalid", status(evaluate([fact("identity:professions", nil, state: "not_applicable", refs: ["review"], reason: "Skip")]), "identity:professions")
    assert_equal "unknown", status(evaluate([fact("finance:pricing", nil, state: "unknown")]), "finance:pricing")
  end

  def test_typed_value_and_artifact_requirements
    entities = [skill("rails")]
    assert_equal "invalid", status(evaluate([fact("hard_skills:skill:rails:level", "invented")], entities: entities), "hard_skills:skill:rails:level")
    assert_equal "unsupported", status(evaluate([fact("hard_skills:skill:rails:evidence")], entities: entities), "hard_skills:skill:rails:evidence")
    result = evaluate([fact("hard_skills:skill:rails:evidence", "Project contribution", state: "supported", refs: ["answer", "artifact"])], entities: entities)
    assert_equal "satisfied", status(result, "hard_skills:skill:rails:evidence")
    assert_equal "invalid", status(evaluate([fact("finance:pricing", "free text")]), "finance:pricing")
    assert_equal "satisfied", status(evaluate([fact("finance:pricing", { "currency" => "USD", "amount_minor" => 3500, "unit" => "hour" })]), "finance:pricing")
  end

  def test_inventories_require_discovered_entities_and_same_fact_sources_merge
    row = fact("hard_skills:skill_inventory", ["portrait"])
    assert_equal "invalid", status(evaluate([row]), "hard_skills:skill_inventory")
    assert_equal "invalid", status(evaluate([row], entities: [skill("portrait"), skill("sewing")]), "hard_skills:skill_inventory")
    rows = [row, fact("hard_skills:skill_inventory", ["portrait"], refs: ["review"])]
    result = evaluate(rows, entities: [skill("portrait")])
    assert_equal result, evaluate(rows.reverse, entities: [skill("portrait")])
    assert_equal ["answer", "review"], result.fetch("checks").find { |c| c["id"] == "hard_skills:skill_inventory" }.fetch("source_ids")
    assert_equal "satisfied", status(evaluate([fact("hard_skills:skill:portrait:evidence", nil, state: "excluded", reason: "No shareable evidence")], entities: [skill("portrait")]), "hard_skills:skill:portrait:evidence")
  end

  def test_rejects_unknown_criteria_and_has_no_question_count_ceiling
    assert_raises(Quality::Invalid) { evaluate([fact("untrusted:criterion")]) }
    entities = 110.times.map { |n| skill("skill-#{n}") }
    assert_equal 881, evaluate([], entities: entities).dig("rubrics", "hard_skills", "possible")
  end
end
