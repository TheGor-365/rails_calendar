require "minitest/autorun"
require_relative "../../../app/services/guided_discovery/plan"
require_relative "../../../app/services/guided_discovery/quality"
require_relative "../../../app/services/guided_discovery/evidence_review"

class GuidedDiscoveryEvidenceReviewTest < Minitest::Test
  Review = GuidedDiscovery::EvidenceReview
  DIGEST = "a" * 64
  ROW_DIGEST = "b" * 64
  SOURCES = { "Q-1" => { "kind" => "legacy_owner_answer", "active" => true, "digest" => "c" * 64,
    "disposition" => "selected", "selected_labels" => ["Portrait photography"], "note" => "Private note" } }.freeze

  def candidate(id = "identity:activities", value = ["Portrait photography"], state: "confirmed", reason: nil, ids: ["Q-1"])
    { "criterion_id" => id, "proposed_state" => state, "value" => value, "reason" => reason, "source_ids" => ids }
  end

  def prepare(candidates = [candidate], entities: [], sources: SOURCES)
    Review.prepare(entities: entities, candidates: candidates, sources: sources,
      source_revision: 2, source_digest: DIGEST, revision_digest: ROW_DIGEST)
  end

  def review(draft, decisions, sources: SOURCES, expected: draft.fetch("digest"), actor: 17)
    Review.review(draft: draft, sources: sources, expected_digest: expected, actor_id: actor, decisions: decisions)
  end

  def id(draft)
    draft.fetch("candidates").first.fetch("id")
  end

  def test_candidate_only_has_zero_credit_and_acceptance_is_source_linked_self_report
    draft = prepare
    preview = Review.preview(draft: draft, sources: SOURCES)
    assert_equal "proposed", preview.fetch("facts").first.fetch("state")
    assert_equal 0.0, preview.dig("quality", "quality_percent")
    assert_equal ["Q-1"], preview.fetch("sources").keys
    accepted = review(draft, { id(draft) => "accept" })
    fact = accepted.fetch("facts").first
    assert_equal "confirmed", fact.fetch("state")
    assert_equal 2, fact.fetch("source_refs").size
    assert_equal "legacy_owner_answer", accepted.dig("sources", "Q-1", "kind")
    assert_equal 1, accepted.fetch("sources").values.count { |source| source["kind"] == "owner_review" }
    assert_operator accepted.dig("quality", "quality_percent"), :>, 0
    refute accepted.dig("quality", "data_complete")
    refute_includes accepted.to_json, "Private note"
    refute_includes accepted.to_json, "internal-predicate-check"
    assert_equal accepted, review(draft, { id(draft) => "accept" })
    refute_equal accepted.fetch("digest"), review(draft, { id(draft) => "accept" }, actor: 18).fetch("digest")
  end

  def test_explicit_reject_and_pending_are_distinct
    draft = prepare([candidate, candidate("identity:experience", "Five years")])
    activity = draft.fetch("candidates").find { |row| row["criterion_id"] == "identity:activities" }
    projection = review(draft, { activity.fetch("id") => "reject" })
    assert_equal ["identity:experience"], projection.fetch("facts").map { |fact| fact.fetch("criterion_id") }
    assert_equal "proposed", projection.fetch("facts").first.fetch("state")
    assert_equal 0.0, projection.dig("quality", "quality_percent")
    assert_raises(Review::Invalid) { review(draft, {}) }
    assert_raises(Review::Invalid) { review(draft, { "foreign" => "accept" }) }
    assert_raises(Review::Invalid) { review(draft, { id(draft) => "approve" }) }
  end

  def test_stable_candidate_id_dedup_and_deterministic_draft
    rows = [candidate, candidate("identity:experience", "Five years")]
    assert_equal prepare(rows), prepare(rows.reverse + rows)
    assert_equal 2, prepare(rows + rows).fetch("candidates").size
    draft = prepare
    stale = SOURCES.merge("Q-1" => SOURCES.fetch("Q-1").merge("digest" => "d" * 64))
    assert_raises(Review::Invalid) { review(draft, { id(draft) => "accept" }, sources: stale) }
    assert_raises(Review::Invalid) { review(draft, { id(draft) => "accept" }, expected: "d" * 64) }
    draft.fetch("candidates").first["value"] = ["Invented"]
    assert_raises(Review::Invalid) { review(draft, { id(draft) => "accept" }) }
  end

  def test_foreign_inactive_forged_source_and_unknown_criterion_denied
    assert_raises(Review::Invalid) { prepare([candidate(ids: ["Q-9"])]) }
    assert_raises(Review::Invalid) { prepare([candidate("unknown:criterion")]) }
    assert_raises(Review::Invalid) { prepare([candidate.merge("state" => "confirmed")]) }
    assert_raises(Review::Invalid) { prepare(sources: SOURCES.merge("Q-1" => SOURCES.fetch("Q-1").merge("active" => false))) }
    assert_raises(Review::Invalid) { prepare(sources: SOURCES.merge("Q-1" => SOURCES.fetch("Q-1").merge("kind" => "owner_review"))) }
  end

  def test_unknown_and_delegated_cannot_turn_into_confirmed_claims
    sources = SOURCES.merge("Q-1" => SOURCES.fetch("Q-1").merge("disposition" => "unknown"))
    assert_raises(Review::Invalid) { prepare(sources: sources) }
    draft = prepare([candidate("finance:pricing", nil, state: "unknown")], sources: sources)
    result = review(draft, { id(draft) => "accept" }, sources: sources)
    assert_equal "unknown", result.fetch("facts").first.fetch("state")
    assert_equal 0.0, result.dig("quality", "quality_percent")
    assert_raises(Review::Invalid) { prepare([candidate("finance:pricing", "invented", state: "delegated")]) }
  end

  def test_typed_pricing_disposition_and_real_evidence_requirements
    assert_raises(Review::Invalid) { prepare([candidate("finance:pricing", "75 USD")]) }
    assert_raises(Review::Invalid) { prepare([candidate("finance:pricing", nil, state: "quote_only")]) }
    assert_raises(Review::Invalid) { prepare([candidate("identity:professions", nil, state: "not_applicable", reason: "Skip")]) }
    draft = prepare([candidate("finance:pricing", { "currency" => "USD", "amount_minor" => 7500, "unit" => "package" })])
    assert_equal "confirmed", review(draft, { id(draft) => "accept" }).fetch("facts").first.fetch("state")
    skill = [{ "kind" => "skill", "id" => "portrait" }]
    proof = candidate("hard_skills:skill:portrait:evidence", "Portfolio sample", state: "supported")
    assert_raises(Review::Invalid) { prepare([proof], entities: skill) }
    sources = SOURCES.merge("A-1" => { "kind" => "artifact", "digest" => "e" * 64, "active" => true })
    draft = prepare([proof.merge("source_ids" => ["Q-1", "A-1"])], entities: skill, sources: sources)
    assert_equal "supported", review(draft, { id(draft) => "accept" }, sources: sources).fetch("facts").first.fetch("state")
  end

  def test_self_reported_skill_example_is_retained_but_never_satisfies_evidence
    skill = [{ "kind" => "skill", "id" => "portrait" }]
    criterion = "hard_skills:skill:portrait:evidence"
    example = "Adjusted portrait light and corrected the shadow"
    sources = SOURCES.merge("Q-1" => SOURCES.fetch("Q-1").merge("selected_labels" => [example], "note" => "Practice session"))
    claim = candidate(criterion, example)
    draft = prepare([claim], entities: skill, sources: sources)
    pending = Review.preview(draft: draft, sources: sources)
    assert_equal "proposed", pending.fetch("facts").first.fetch("state")
    accepted = review(draft, { id(draft) => "accept" }, sources: sources)
    fact = accepted.fetch("facts").first
    assert_equal "confirmed", fact.fetch("state")
    assert_equal example, fact.fetch("value")
    assert_includes fact.fetch("source_refs").map { |ref| ref.fetch("id") }, "Q-1"
    check = accepted.dig("quality", "checks").find { |row| row.fetch("id") == criterion }
    assert_equal "unsupported", check.fetch("status")
    assert_equal 0.0, accepted.dig("quality", "quality_percent")
    assert_raises(Review::Invalid) { prepare([claim.merge("value" => "Invented commercial project")], entities: skill, sources: sources) }
    assert_raises(Review::Invalid) { prepare([claim.merge("proposed_state" => "supported")], entities: skill, sources: sources) }
    unresolved = sources.merge("Q-1" => sources.fetch("Q-1").merge("disposition" => "unknown"))
    assert_raises(Review::Invalid) { prepare([claim], entities: skill, sources: unresolved) }
    assert_raises(Review::Invalid) { prepare([claim], entities: skill, sources: sources.merge("Q-1" => sources.fetch("Q-1").merge("kind" => "artifact"))) }
  end

  def test_conflicting_candidates_do_not_silently_resolve
    draft = prepare([candidate("identity:experience", "Two years"), candidate("identity:experience", "Five years")])
    decisions = draft.fetch("candidates").to_h { |row| [row.fetch("id"), "accept"] }
    result = review(draft, decisions)
    check = result.dig("quality", "checks").find { |row| row["id"] == "identity:experience" }
    assert_equal "contradictory", check.fetch("status")
    refute result.dig("quality", "critical_ready")
  end
end
