require "test_helper"

class GuidedDiscoveryPortfolioFaqContextTest < ActiveSupport::TestCase
  Plan = GuidedDiscovery::AdaptivePlan
  Legacy = GuidedDiscovery::Plan
  Context = GuidedDiscovery::PortfolioFaqContext
  DIGEST = "a" * 64

  def setup
    old = Legacy.append(Legacy.empty(locale: "en"), proposal: { "questions" => [
      { "text" => "Which work?", "multiple" => false, "options" => ["Tailoring", "Photography"], "source_ids" => [] }
    ] }, source_ids: [])
    old = Legacy.answer(old, question_id: "Q-1", selected: ["O-1"], note: "")
    @plan = Plan.start(legacy: old, locale: "en")
    @plan = register(@plan, "case", "Practice garment")
    @plan = register(@plan, "service", "Garment alterations")
    @case = entity(@plan, "case")
    @service = entity(@plan, "service")
    @cp = "portfolio:case:#{@case}:"
    @sp = "services:service:#{@service}:"
    @plan = accept(@plan, [
      fact(@cp + "contribution", "Personal stitching"),
      fact(@cp + "outcome", "Practice garment"),
      fact(@sp + "scope", "Hem alterations only"),
      fact(@sp + "pricing", nil, "quote_only", "Inspect garment first"),
      fact("consultation:faq", "Manual owner FAQ retained"),
      fact("client_fit:exclusions", "No leather alterations")
    ])
  end

  def sources(plan)
    Plan.legacy_sources(plan, source_digest: DIGEST).merge("A-1" => {
      "kind" => "artifact", "digest" => "c" * 64, "active" => true })
  end

  def register(plan, kind, label)
    Plan.register(plan, declarations: [{ "kind" => kind, "label" => label, "source_ids" => ["Q-1"] }], sources: sources(plan))
  end

  def entity(plan, kind)
    plan.fetch("entities").find { |row| row.fetch("kind") == kind }.fetch("id")
  end

  def fact(id, value, state = "confirmed", reason = nil, source = "Q-1")
    { "criterion_id" => id, "proposed_state" => state, "value" => value, "reason" => reason, "source_ids" => [source] }
  end

  def accept(plan, candidates)
    draft = Plan.draft(plan, candidates: candidates, sources: sources(plan), source_revision: 5,
      source_digest: DIGEST, revision_digest: "b" * 64)
    Plan.apply_review(plan, draft: draft, sources: sources(plan), expected_digest: draft.fetch("digest"),
      actor_id: 7, decisions: draft.fetch("candidates").to_h { |row| [row.fetch("id"), "accept"] })
  end

  def args(plan = @plan)
    { plan: plan, sources: sources(plan), source_revision: 5, source_digest: DIGEST, revision_digest: "b" * 64,
      case_ids: [@case], service_ids: [@service], policy_ids: ["client_fit:exclusions"] }
  end

  def faq
    { "question" => "What does the alteration cost?", "service_id" => @service, "criterion_ids" => [@sp + "pricing"] }
  end

  def preview(plan = @plan, rows = [faq], case_ids = [@case])
    binding = args(plan)
    Context.preview(**binding, expected_digest: Context.build(**binding).fetch("digest"),
      proposal: { "case_ids" => case_ids, "faq" => rows })
  end

  test "private portfolio gaps and FAQ facts retain manual text and quote only" do
    before = Legacy.digest(@plan)
    result = preview
    kase = result.fetch("cases").sole
    assert_equal @case, kase.fetch("case_id")
    assert_equal "evidence_gap", kase.fetch("state")
    assert_equal "Personal stitching", kase.dig("facts", "contribution", "value")
    refute kase.fetch("publication_allowed")
    answer = result.fetch("faq").sole.fetch("answer_facts").sole
    assert_equal "quote_only", answer.fetch("state")
    assert_nil answer.fetch("value")
    assert_equal "Inspect garment first", answer.fetch("reason")
    assert_equal "Manual owner FAQ retained", result.dig("existing_faq", "value")
    assert_equal result, preview
    assert_equal "no_change", preview(@plan, [], []).fetch("state")
    assert_equal before, Legacy.digest(@plan)
    refute result.fetch("publication_allowed")
  end

  test "case evidence and rights remain independent private review gates" do
    evidenced = accept(@plan, [fact(@cp + "evidence", "Practice sample", "supported", nil, "A-1")])
    assert_equal "rights_review_required", preview(evidenced).fetch("cases").sole.fetch("state")
    restricted = accept(evidenced, [fact(@cp + "sharing_rights", nil, "excluded", "No permission")])
    assert_equal "private_only", preview(restricted).fetch("cases").sole.fetch("state")
    permitted = accept(evidenced, [fact(@cp + "sharing_rights", "Owner permits review")])
    row = preview(permitted).fetch("cases").sole
    assert_equal "review_required", row.fetch("state")
    refute row.fetch("publication_allowed")
  end

  test "one evidence task follows current case source and actionable artifact lifecycle" do
    row = Context.build(**args).fetch("cases").sole
    missing = { "state" => "missing" }
    unreviewed = { "state" => "attached", "review_state" => "unreviewed", "review_recorded" => false }
    task = Context.case_evidence_task(row, missing)
    assert_equal @cp + "evidence", task.fetch("criterion_id")
    assert_equal "upload", task.fetch("action")
    assert_equal "adaptive-case-artifact-form", task.fetch("anchor")
    assert_equal task, Context.case_evidence_task(row, missing)
    review = Context.case_evidence_task(row, unreviewed)
    assert_equal task.fetch("id"), review.fetch("id")
    assert_equal "review", review.fetch("action")
    assert_equal "adaptive-case-artifact-review", review.fetch("anchor")
    %w[stale unavailable].each do |state|
      replacement = Context.case_evidence_task(row, { "state" => state })
      assert_equal task.fetch("id"), replacement.fetch("id")
      assert_equal "replace", replacement.fetch("action")
    end
    assert_equal "replace", Context.case_evidence_task(row, unreviewed.merge("review_recorded" => true)).fetch("action")
    assert_nil Context.case_evidence_task(row, nil)
    assert_nil Context.case_evidence_task(row.merge("source_state" => "stale"), missing)
    assert_nil Context.case_evidence_task(row, { "state" => "attached", "review_state" => "reviewed" })
    evidenced = accept(@plan, [fact(@cp + "evidence", "Practice sample", "supported", nil, "A-1")])
    assert_nil Context.case_evidence_task(Context.build(**args(evidenced)).fetch("cases").sole, missing)
    %w[not_applicable contradictory proposed unconfirmed unknown delegated invalid unbound].each do |status|
      other = row.merge("facts" => row.fetch("facts").merge("evidence" => row.dig("facts", "evidence").merge("status" => status)))
      assert_nil Context.case_evidence_task(other, missing), status
    end
    rebound = row.merge("source_refs" => [{ "id" => "Q-1", "digest" => "f" * 64 }])
    refute_equal task.fetch("id"), Context.case_evidence_task(rebound, missing).fetch("id")
  end

  test "FAQ uses only selected reviewed facts and rejects fabricated answer fields and duplicates" do
    policy = { "question" => "Which materials are excluded?", "service_id" => nil,
      "criterion_ids" => ["client_fit:exclusions"] }
    assert_equal "No leather alterations", preview(@plan, [policy]).fetch("faq").sole.fetch("answer_facts").sole.fetch("value")
    assert_raises(Context::Invalid) { preview(@plan, [faq.merge("answer" => "100 EUR")]) }
    assert_raises(Context::Invalid) { preview(@plan, [faq.merge("criterion_ids" => [@sp + "acceptance"])]) }
    assert_raises(Context::Invalid) { preview(@plan, [faq.merge("criterion_ids" => ["client_fit:exclusions"])]) }
    assert_raises(Context::Invalid) { preview(@plan, [policy.merge("criterion_ids" => ["finance:pricing"])]) }
    assert_raises(Context::Invalid) { preview(@plan, [faq, faq.merge("question" => " what  does the ALTERATION cost? ")]) }
    assert_raises(Context::Invalid) { preview(@plan, [faq.merge("service_id" => "foreign")]) }
    assert_raises(Context::Invalid) { preview(@plan, [], ["foreign-case"]) }
    assert_raises(Context::Invalid) { Context.preview(**args, expected_digest: "f" * 64, proposal: { "case_ids" => [], "faq" => [] }) }
  end

  test "stale identities and out of scope policy selections fail closed" do
    stale = Plan.answer(@plan, question_id: "Q-1", selected: ["O-2"], note: "")
    assert_raises(Context::Invalid) { Context.build(**args(stale)) }
    assert_raises(Context::Invalid) { Context.build(**args.merge(policy_ids: ["foreign:policy"])) }
    assert_raises(Context::Invalid) { Context.build(**args.merge(service_ids: [@service, @service])) }
    assert_raises(Context::Invalid) { Context.build(**args.merge(case_ids: [], service_ids: [], policy_ids: [])) }
  end
end
