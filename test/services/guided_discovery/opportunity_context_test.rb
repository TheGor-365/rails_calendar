require "test_helper"

class GuidedDiscoveryOpportunityContextTest < ActiveSupport::TestCase
  Adaptive = GuidedDiscovery::AdaptivePlan
  Legacy = GuidedDiscovery::Plan
  Context = GuidedDiscovery::OpportunityContext
  DIGEST = "a" * 64

  def setup
    legacy = Legacy.append(Legacy.empty(locale: "en"), proposal: { "questions" => [
      { "text" => "Which work do you perform?", "multiple" => false,
        "options" => ["Portrait photography", "Tailoring"], "source_ids" => [] }
    ] }, source_ids: [])
    legacy = Legacy.answer(legacy, question_id: "Q-1", selected: ["O-1"], note: "")
    @plan = Adaptive.start(legacy: legacy, locale: "en")
    @plan = register(@plan, "skill", "Portrait lighting")
    @skill = @plan.fetch("entities").sole.fetch("id")
    @prefix = "hard_skills:skill:#{@skill}:"
    @plan = accept(@plan, [fact(@prefix + "level", "independent"), fact(@prefix + "autonomy", "independent"),
      fact(@prefix + "willingness", "actively_offer")])
  end

  def sources(plan)
    Adaptive.legacy_sources(plan, source_digest: DIGEST)
  end

  def register(plan, kind, label)
    Adaptive.register(plan, declarations: [{ "kind" => kind, "label" => label, "source_ids" => ["Q-1"] }],
      sources: sources(plan))
  end

  def fact(id, value)
    { "criterion_id" => id, "proposed_state" => "confirmed", "value" => value, "reason" => nil, "source_ids" => ["Q-1"] }
  end

  def accept(plan, candidates)
    draft = Adaptive.draft(plan, candidates: candidates, sources: sources(plan), source_revision: 5,
      source_digest: DIGEST, revision_digest: "b" * 64)
    Adaptive.apply_review(plan, draft: draft, sources: sources(plan), expected_digest: draft.fetch("digest"),
      actor_id: 7, decisions: draft.fetch("candidates").to_h { |row| [row.fetch("id"), "accept"] })
  end

  def args(plan = @plan)
    { plan: plan, sources: sources(plan), source_revision: 5, source_digest: DIGEST,
      revision_digest: "b" * 64, skill_ids: [@skill] }
  end

  def hypothesis
    { "label" => "Studio portrait session", "skill_ids" => [@skill],
      "criterion_ids" => %w[level autonomy willingness].map { |field| @prefix + field },
      "client_problem" => "Needs a portrait", "outcome" => "Proposed studio portraits", "scope" => "One subject",
      "acceptance" => "Agree selection before delivery", "prerequisites" => ["Studio access"],
      "exclusions" => ["Event coverage"], "inputs" => ["Brief"], "deliverables" => ["Portrait images"] }
  end

  def preview(plan = @plan, rows = [hypothesis], **overrides)
    binding = args(plan).merge(overrides)
    Context.preview(**binding, expected_digest: Context.build(**binding).fetch("digest"), proposal: { "services" => rows })
  end

  test "current reviewed skill gives private hypothesis and no change is not completion" do
    packet = Context.build(**args)
    assert_equal packet, Context.build(**args)
    before = Legacy.digest(@plan)
    result = preview
    row = result.fetch("services").sole
    assert_equal "propose_new", row.fetch("action")
    assert_equal "evaluate_first", row.fetch("mode")
    assert_equal "proposed", row.fetch("state")
    assert row.fetch("source_refs").any? { |ref| ref.fetch("id") == "Q-1" }
    assert_equal "private", result.fetch("visibility")
    refute result.fetch("publication_allowed")
    assert_equal result, preview
    assert_equal "no_change", preview(@plan, []).fetch("state")
    assert_equal before, Legacy.digest(@plan)
    assert_empty @plan.fetch("entities").select { |entity| entity.fetch("kind") == "service" }
  end

  test "unpresented evidence duplicate and forged authority are rejected" do
    invalid = Context::Invalid
    assert_raises(invalid) { preview(@plan, [hypothesis.merge("skill_ids" => ["foreign"])]) }
    assert_raises(invalid) { preview(@plan, [hypothesis.merge("criterion_ids" => [@prefix + "level"])]) }
    assert_raises(invalid) { preview(@plan, [hypothesis.merge("criterion_ids" => hypothesis.fetch("criterion_ids") + ["finance:pricing"])]) }
    assert_raises(invalid) { preview(@plan, [hypothesis.merge("publication_allowed" => true)]) }
    assert_raises(invalid) { preview(@plan, [hypothesis, hypothesis.merge("label" => " studio  PORTRAIT session ")]) }
    assert_raises(invalid) { Context.preview(**args, expected_digest: "f" * 64, proposal: { "services" => [hypothesis] }) }
    assert_raises(invalid) { Context.build(**args.merge(skill_ids: [@skill, @skill])) }
    assert_raises(invalid) { Context.build(**args.merge(skill_ids: ["foreign"])) }
  end

  test "existing identity is review only and manual facts survive unchanged" do
    plan = register(@plan, "service", "Studio portrait session")
    id = plan.fetch("entities").find { |entity| entity.fetch("kind") == "service" }.fetch("id")
    assert_raises(Context::Invalid) { preview(plan) } # unlinked service not in presented scope
    plan = accept(plan, [fact("services:service:#{id}:capability_refs", [@skill]),
      fact("services:service:#{id}:scope", "Manually selected two subjects")])
    before = Legacy.digest(plan)
    row = preview(plan).fetch("services").sole
    assert_equal "review_existing", row.fetch("action")
    assert_equal id, row.fetch("existing_service_id")
    assert_equal "Manually selected two subjects", row.dig("existing_service", "facts", "scope", "value")
    assert_equal "One subject", row.fetch("scope")
    assert_equal before, Legacy.digest(plan)
  end

  test "unreviewed excluded and stale skills cannot be offered" do
    unreviewed = register(@plan, "skill", "Tailoring")
    other = unreviewed.fetch("entities").find { |entity| entity.fetch("id") != @skill }.fetch("id")
    assert_raises(Context::Invalid) { Context.build(**args(unreviewed).merge(skill_ids: [other])) }
    excluded = accept(@plan, [fact(@prefix + "autonomy", "excluded")])
    assert_raises(Context::Invalid) { Context.build(**args(excluded)) }
    stale = Adaptive.answer(@plan, question_id: "Q-1", selected: ["O-2"], note: "")
    assert_raises(Context::Invalid) { Context.build(**args(stale)) }
  end
end
