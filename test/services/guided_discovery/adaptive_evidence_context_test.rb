require "minitest/autorun"
require_relative "../../../app/services/guided_discovery/plan"
require_relative "../../../app/services/guided_discovery/quality"
require_relative "../../../app/services/guided_discovery/answer_sources"
require_relative "../../../app/services/guided_discovery/gap_planner"
require_relative "../../../app/services/guided_discovery/evidence_review"
require_relative "../../../app/services/guided_discovery/adaptive_plan"
require_relative "../../../app/services/guided_discovery/adaptive_evidence_context"

class GuidedDiscoveryAdaptiveEvidenceContextTest < Minitest::Test
  Context = GuidedDiscovery::AdaptiveEvidenceContext
  Plan = GuidedDiscovery::AdaptivePlan
  Legacy = GuidedDiscovery::Plan
  DIGEST = "a" * 64
  REVISION = "b" * 64

  def draft
    old = Legacy.append(Legacy.empty(locale: "en"), proposal: { "questions" => [
      { "text" => "What work do you perform?", "options" => ["Portrait photography", "Tailoring"], "multiple" => false, "source_ids" => [] },
      { "text" => "Which professions?", "options" => ["Photographer", "Tailor"], "multiple" => true, "source_ids" => [] },
      { "text" => "Which payment method?", "options" => ["Invoice", "Cash"], "multiple" => false, "source_ids" => [] }
    ] }, source_ids: [])
    old = Legacy.answer(old, question_id: "Q-1", selected: ["O-1"], note: "Studio work")
    old = Legacy.answer(old, question_id: "Q-2", selected: ["O-1"], note: "")
    old = Legacy.answer(old, question_id: "Q-3", selected: ["O-1"], note: "Unrelated finance")
    plan = Plan.start(legacy: old, locale: "en")
    %w[identity:activities identity:professions finance:payment].each_with_index do |criterion, index|
      plan.fetch("questions").fetch(index)["criterion_id"] = criterion
    end
    plan
  end

  def args(plan, ids = ["Q-1"])
    { plan: plan, sources: Plan.legacy_sources(plan, source_digest: DIGEST),
      source_revision: 5, source_digest: DIGEST, revision_digest: REVISION, question_ids: ids }
  end

  def candidate
    { "criterion_id" => "identity:activities", "proposed_state" => "confirmed",
      "value" => ["Portrait photography"], "reason" => nil, "source_ids" => ["Q-1"] }
  end

  def entity
    { "kind" => "profession", "label" => "Photographer", "source_ids" => ["Q-2"] }
  end

  def preview(plan, candidates: [candidate], entities: [], ids: ["Q-1"], **changes)
    binding = args(plan, ids).merge(changes)
    packet = Context.build(**binding)
    Context.preview(**binding, expected_digest: packet.fetch("digest"),
      proposal: { "candidates" => candidates, "entities" => entities })
  end

  def test_packet_has_only_selected_labels_and_bound_answer
    plan = draft
    packet = Context.build(**args(plan))
    assert_includes packet.fetch("input"), "Portrait photography"
    assert_includes packet.fetch("input"), "Studio work"
    refute_includes packet.fetch("input"), "Unrelated finance"
    refute_includes packet.fetch("input"), "Tailoring"
    assert_equal packet, Context.build(**args(plan))
    refute_equal packet.fetch("digest"), Context.build(**args(plan).merge(source_revision: 6)).fetch("digest")
    assert_operator packet.fetch("input").bytesize, :<=, Context::MAX_INPUT_BYTES
  end

  def test_extraction_preview_never_registers_or_confirms
    plan = draft
    original = Marshal.dump(plan)
    result = preview(plan, entities: [entity], ids: %w[Q-1 Q-2])
    assert_equal "proposed", result.dig("projection", "facts").first.fetch("state")
    assert_equal 0.0, result.dig("projection", "quality", "quality_percent")
    assert_equal "proposed", result.fetch("entity_proposals").first.fetch("state")
    assert_empty result.dig("draft", "entities")
    assert_equal original, Marshal.dump(plan)
  end

  def test_reject_wrong_criterion_unpresented_answer_or_entity_kind
    plan = draft
    assert_raises(Context::Invalid) { preview(plan, candidates: [candidate.merge("source_ids" => ["Q-3"])], ids: %w[Q-1 Q-3]) }
    assert_raises(Context::Invalid) { preview(plan, candidates: [candidate.merge("criterion_id" => "finance:payment")]) }
    assert_raises(Context::Invalid) { preview(plan, entities: [entity]) }
    assert_raises(Context::Invalid) { preview(plan, entities: [entity.merge("kind" => "skill")], ids: %w[Q-1 Q-2]) }
    inventory = candidate.merge("criterion_id" => "identity:professions", "value" => ["invented"], "source_ids" => ["Q-2"])
    assert_raises(Context::Invalid) { preview(plan, candidates: [inventory], ids: ["Q-2"]) }
  end

  def test_safe_rejection_codes_distinguish_scope_inventory_and_typed_errors
    plan = draft
    cases = [
      ["candidate_source_scope", { candidates: [candidate.merge("source_ids" => ["Q-3"])], ids: %w[Q-1 Q-3] }],
      ["entity_source_scope", { entities: [entity] }],
      ["inventory_requires_review", { candidates: [candidate.merge("criterion_id" => "identity:professions",
        "source_ids" => ["Q-2"])], ids: ["Q-2"] }],
      ["disposition_value", { candidates: [candidate.merge("proposed_state" => "unknown")] }]
    ]
    cases.each do |code, options|
      error = assert_raises(Context::Invalid) { preview(plan, **options) }
      assert_equal code, error.reason_code
    end
    assert_equal "validation_failed", Context::Invalid.new("private provider text").reason_code
  end

  def test_unknown_answer_cannot_assert_fact_or_entity
    plan = Plan.answer(draft, question_id: "Q-1", selected: ["unknown"], note: "")
    assert_raises(Context::Invalid) { preview(plan) }
    result = preview(plan, candidates: [candidate.merge("proposed_state" => "unknown", "value" => nil)])
    assert_equal "unknown", result.dig("draft", "candidates").first.fetch("proposed_state")
    plan = Plan.answer(plan, question_id: "Q-2", selected: ["delegate"], note: "")
    assert_raises(Context::Invalid) { preview(plan, candidates: [], entities: [entity], ids: ["Q-2"]) }
  end

  def test_stale_packet_source_and_unclassified_answer_rejected
    plan = draft
    old = args(plan)
    packet = Context.build(**old)
    changed = Plan.answer(plan, question_id: "Q-1", selected: ["O-2"], note: "")
    assert_raises(Context::Invalid) do
      Context.preview(**args(changed), expected_digest: packet.fetch("digest"),
        proposal: { "candidates" => [candidate], "entities" => [] })
    end
    assert_raises(Context::Invalid) { Context.build(**old.merge(sources: old.fetch(:sources).merge("Q-1" => old.fetch(:sources).fetch("Q-1").merge("digest" => "d" * 64)))) }
    plan.fetch("questions").first.delete("criterion_id")
    assert_raises(Context::Invalid) { Context.build(**args(plan)) }
    assert_raises(Context::Invalid) { Context.build(**args(plan, %w[Q-1 Q-1])) }
  end

  def test_choice_condition_survives_extraction_and_blocks_confirmation
    plan = Plan.answer(draft, question_id: "Q-1", selected: ["O-1"], note: "Studio work",
      conditions: { "O-1" => "Only when a studio is available" })

    packet = Context.build(**args(plan))
    answer = JSON.parse(packet.fetch("input")).fetch("answers").sole.fetch("answer")
    assert_equal "conditional", answer.fetch("disposition")
    assert_equal "choice_condition_pending", answer.fetch("status")
    assert_equal "O-1", answer.fetch("choice_conditions").sole.fetch("option_id")
    assert_equal "Only when a studio is available", answer.fetch("choice_conditions").sole.fetch("condition")

    error = assert_raises(Context::Invalid) { preview(plan) }
    assert_equal "unresolved_source", error.reason_code
  end


end
