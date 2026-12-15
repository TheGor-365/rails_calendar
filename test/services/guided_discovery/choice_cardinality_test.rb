require "minitest/autorun"
require_relative "../../../app/services/guided_discovery/plan"
require_relative "../../../app/services/guided_discovery/quality"
require_relative "../../../app/services/guided_discovery/choice_cardinality"

class ChoiceCardinalityTest < Minitest::Test
  Policy = GuidedDiscovery::ChoiceCardinality
  Plan = GuidedDiscovery::Plan

  def test_inventory_and_compatible_list_fields_are_multiple
    GuidedDiscovery::Quality::LIST_FIELDS.each do |field|
      assert_equal "multiple", Policy.for_target("field" => field), field
    end
    assert_equal "single", Policy.for_target("field" => "level")
    %w[autonomy willingness payment pricing].each do |field|
      assert_equal "contextual", Policy.for_target("field" => field), field
    end
  end

  def test_provider_input_has_version_and_does_not_modify_legacy_context
    context = { "targets" => [{ "attempt_key" => "a", "field" => "professions" }] }
    before = Marshal.dump(context)
    input = JSON.parse(Policy.provider_input(context))
    assert_equal Policy::VERSION, input.fetch("choice_policy_version")
    assert_equal "multiple", input.fetch("targets").first.fetch("choice_cardinality")
    assert_equal before, Marshal.dump(context)
  end

  def test_mismatch_is_rejected_in_both_directions
    context = { "targets" => [
      { "attempt_key" => "a", "field" => "professions" },
      { "attempt_key" => "b", "field" => "level" },
      { "attempt_key" => "c", "field" => "payment" }
    ] }
    assert Policy.validate!(context, "questions" => [
      { "attempt_key" => "a", "multiple" => true },
      { "attempt_key" => "b", "multiple" => false },
      { "attempt_key" => "c", "multiple" => true }
    ])
    [["a", false], ["b", true], ["c", "true"]].each do |key, multiple|
      assert_raises(Policy::Invalid) do
        Policy.validate!(context, "questions" => [{ "attempt_key" => key, "multiple" => multiple }])
      end
    end
  end

  def test_cardinality_is_derived_from_exact_typed_criterion_without_rewriting_saved_card
    service_id = "E-#{'a' * 64}"
    capability = { "criterion_id" => "services:service:#{service_id}:capability_refs", "multiple" => false }
    assert_equal "capability_refs", Policy.field_for_criterion(capability.fetch("criterion_id"))
    assert_equal "multiple", Policy.for_card(capability)
    assert Policy.multiple?(capability)
    assert_equal false, capability.fetch("multiple")

    level = { "criterion_id" => "hard_skills:skill:#{service_id}:level", "multiple" => true }
    assert_equal "single", Policy.for_card(level)
    refute Policy.multiple?(level)

    autonomy = { "criterion_id" => "hard_skills:skill:#{service_id}:autonomy", "multiple" => true }
    assert_equal "contextual", Policy.for_card(autonomy)
    assert Policy.multiple?(autonomy)
    refute Policy.multiple?(autonomy.merge("multiple" => false))

    assert Policy.multiple?("multiple" => true)
    assert_nil Policy.field_for_criterion("identity:service:#{service_id}:capability_refs")
  end

  def test_typed_list_cardinality_overrides_legacy_card_flag_only_in_adaptive_answers
    service_id = "E-#{'b' * 64}"
    criterion = "services:service:#{service_id}:capability_refs"
    plan = Plan.append(Plan.empty(locale: "en"), proposal: { "questions" => [
      { "text" => "Which capabilities belong to this service?", "multiple" => false,
        "options" => ["Rails", "Vue"], "source_ids" => [] }
    ] }, source_ids: [])
    plan.fetch("questions").first["criterion_id"] = criterion

    assert_raises(Plan::Invalid) do
      Plan.answer(plan, question_id: "Q-1", selected: %w[O-1 O-2], note: "")
    end
    answered = Plan.answer(plan, question_id: "Q-1", selected: %w[O-1 O-2], note: "",
      assessments: { "O-1" => "high" },
      conditions: { "O-1" => "If the client provides the required assets" }, adaptive: true)

    assert_equal false, answered.fetch("questions").first.fetch("multiple"),
      "the immutable historical card flag is not silently rewritten"
    assert_equal %w[O-1 O-2], answered.dig("answers", "Q-1", "selected")
    assert_equal "applicability", answered.dig("answers", "Q-1", "assessment", "dimension")
    assert_equal({ "O-1" => "high", "O-2" => nil },
      answered.dig("answers", "Q-1", "assessment", "values"))
    assert_equal({ "O-1" => "If the client provides the required assets" },
      answered.dig("answers", "Q-1", "conditions", "values"))
    assert_raises(Plan::Invalid) do
      Plan.answer(answered, question_id: "Q-1", selected: %w[O-1 unknown], note: "", adaptive: true)
    end
  end

end
