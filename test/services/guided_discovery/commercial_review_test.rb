require "test_helper"

class GuidedDiscoveryCommercialReviewTest < ActiveSupport::TestCase
  Review = GuidedDiscovery::CommercialReview
  Plan = GuidedDiscovery::Plan
  Adaptive = GuidedDiscovery::AdaptivePlan

  def setup
    @plan = Adaptive.start(legacy: Plan.empty(locale: "en"), locale: "en")
    @plan = @plan.merge("manual_marker" => { "keep" => true })
  end

  def row(scope = "Original")
    { "id" => "OP-test", "scope" => scope, "visibility" => "private", "publication_allowed" => false }
  end

  def settled(rows = [row], request: "a" * 64)
    body = { "services" => rows, "visibility" => "private", "publication_allowed" => false,
      "packet_digest" => "b" * 64 }
    { "operation" => "professional_opportunity_v1", "request_digest" => request,
      "preview" => body.merge("digest" => Plan.digest(body)) }
  end

  def apply(plan = @plan, result = settled, decisions = { "OP-test" => "accept" })
    Review.apply(plan: plan, settled: result, expected_digest: result.dig("preview", "digest"),
      decisions: decisions, actor_id: 7, source_digest: "c" * 64, base_revision: 4, revision_digest: "d" * 64)
  end

  test "accepted private candidate leaves canonical registry and manual values unchanged" do
    updated = apply
    assert_equal @plan, updated.except("commercial_reviews", "commercial_candidates")
    candidate = updated.fetch("commercial_candidates").fetch("OP-test")
    assert_equal "private_reviewed_candidate", candidate.fetch("state")
    assert candidate.fetch("requires_revalidation")
    refute candidate.fetch("publication_allowed")
    assert_equal "retained", updated.dig("commercial_reviews", "a" * 64, "decisions", "OP-test", "outcome")
    assert_raises(Review::Invalid) { apply(updated) }
  end

  test "later changed hypothesis does not replace existing candidate or manual state" do
    first = apply
    same = apply(first, settled([row], request: "e" * 64))
    assert_equal "already_retained", same.dig("commercial_reviews", "e" * 64, "decisions", "OP-test", "outcome")
    changed = apply(same, settled([row("Changed")], request: "f" * 64))
    assert_equal first.fetch("commercial_candidates"), changed.fetch("commercial_candidates")
    assert_equal "existing_preserved", changed.dig("commercial_reviews", "f" * 64, "decisions", "OP-test", "outcome")
    rejected = apply(changed, settled([row], request: "1" * 64), { "OP-test" => "reject" })
    assert_equal first.fetch("commercial_candidates"), rejected.fetch("commercial_candidates")
  end

  test "empty result is reviewed no change and every candidate must be decided" do
    assert_raises(Review::Invalid) { apply(@plan, settled, {}) }
    assert_raises(Review::Invalid) { apply(@plan, settled, { "OP-test" => "accept", "foreign" => "reject" }) }
    assert_raises(Review::Invalid) { apply(@plan, settled([row, row])) }
    empty = apply(@plan, settled([]), {})
    assert_empty empty.fetch("commercial_candidates")
    assert_equal "no_change_reviewed", empty.dig("commercial_reviews", "a" * 64, "state")
    assert_raises(Review::Invalid) { apply(@plan, settled([row.merge("publication_allowed" => true)])) }
  end

  test "explicit replacement preserves prior review and validates the lifecycle proof" do
    first = apply
    id = "OP-test"
    old = first.fetch("commercial_candidates").fetch(id)
    result = settled([row("Revised scope")], request: "b" * 64)
    reviewed = apply(first, result)
    fresh = result.fetch("preview").fetch("services").sole
    args = { plan: reviewed, preview: result.fetch("preview"), candidate_id: id,
      expected_candidate_digest: old.fetch("candidate_digest"), review_request_digest: "b" * 64,
      expected_replacement_digest: Plan.digest(fresh), actor_id: 7, source_digest: "c" * 64,
      base_revision: 6, revision_digest: "e" * 64 }
    assert_raises(Review::Invalid) { Review.replace(**args.merge(expected_candidate_digest: "f" * 64)) }
    assert_raises(Review::Invalid) { Review.replace(**args.merge(expected_replacement_digest: "f" * 64)) }
    assert_raises(Review::Invalid) { Review.replace(**args.merge(actor_id: 8)) }
    updated = Review.replace(**args)
    retained = updated.fetch("commercial_candidates").fetch(id)
    assert_equal fresh, retained.fetch("candidate")
    assert_equal reviewed.fetch("commercial_reviews"), updated.fetch("commercial_reviews")
    assert_equal old, reviewed.fetch("commercial_candidates").fetch(id)
    assert Review.retention_valid?(updated, id, retained, 7)
    refute Review.retention_valid?(updated.merge("commercial_candidate_replacements" => {}), id, retained, 7)
    assert_raises(Review::Invalid) { Review.replace(**args.merge(plan: updated)) }
  end

  test "explicit revocation leaves immutable review and prevents silent restoration" do
    first = apply
    id = "OP-test"
    old = first.fetch("commercial_candidates").fetch(id)
    args = { plan: first, candidate_id: id, expected_candidate_digest: old.fetch("candidate_digest"),
      actor_id: 7, source_digest: "c" * 64, base_revision: 5, revision_digest: "e" * 64 }
    assert_raises(Review::Invalid) { Review.revoke(**args.merge(expected_candidate_digest: "f" * 64)) }
    assert_raises(Review::Invalid) { Review.revoke(**args.merge(actor_id: 8)) }
    updated = Review.revoke(**args)
    assert_empty updated.fetch("commercial_candidates")
    assert_equal first.fetch("commercial_reviews"), updated.fetch("commercial_reviews")
    assert_equal old, first.fetch("commercial_candidates").fetch(id)
    event = updated.fetch("commercial_candidate_revocations").fetch(id)
    assert_equal Plan.digest(event.except("digest")), event.fetch("digest")
    assert_equal old.fetch("candidate_digest"), event.fetch("previous_candidate_digest")
    later = apply(updated, settled([row("Changed again")], request: "b" * 64))
    assert_empty later.fetch("commercial_candidates")
    assert_equal "revocation_preserved", later.dig("commercial_reviews", "b" * 64, "decisions", id, "outcome")
  end
end
