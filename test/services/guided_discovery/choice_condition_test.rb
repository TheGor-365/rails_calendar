require "minitest/autorun"
require_relative "../../../app/services/guided_discovery/plan"
require_relative "../../../app/services/guided_discovery/answer_sources"
require_relative "../../../app/services/guided_discovery/choice_condition"

class ChoiceConditionTest < Minitest::Test
  Plan = GuidedDiscovery::Plan
  Sources = GuidedDiscovery::AnswerSources
  Condition = GuidedDiscovery::ChoiceCondition
  DIGEST = "a" * 64

  def fixture
    plan = Plan.append(Plan.empty(locale: "en"), proposal: { "questions" => [
      { "text" => "Which work can you take on?", "multiple" => true,
        "options" => ["Routine Rails fixes", "Production migrations"], "source_ids" => [] }
    ] }, source_ids: [])
    plan.fetch("questions").first["criterion_id"] = "hard_skills:skill:inventory"
    plan
  end

  def test_conditions_are_bound_only_to_selected_choices_and_project_as_unresolved
    plan = Plan.answer(fixture, question_id: "Q-1", selected: %w[O-1 O-2], note: "",
      conditions: { "O-1" => "When a reproducible test case is supplied" }, adaptive: true)

    assert_equal({ "O-1" => "When a reproducible test case is supplied" },
      plan.dig("answers", "Q-1", "conditions", "values"))
    source = Sources.build(plan: plan, source_digest: DIGEST, adaptive: true).sole
    assert_equal "conditional", source.fetch("disposition")
    assert_equal "choice_condition_pending", source.fetch("status")
    assert_equal [{
      "option_id" => "O-1", "label" => "Routine Rails fixes", "state" => "conditional",
      "condition" => "When a reproducible test case is supplied",
      "version" => Condition::VERSION, "provenance" => "owner_self_report"
    }], source.fetch("choice_conditions")
  end

  def test_deselecting_a_choice_drops_its_condition_without_affecting_unrelated_answers
    plan = fixture
    plan = Plan.answer(plan, question_id: "Q-1", selected: %w[O-1 O-2], note: "",
      conditions: { "O-1" => "When a reproducible test case is supplied" }, adaptive: true)
    plan = Plan.append(plan, proposal: { "questions" => [
      { "text" => "Which test framework do you use?", "multiple" => false,
        "options" => ["RSpec", "Minitest"], "source_ids" => ["Q-1"] }
    ] }, source_ids: [])
    plan = Plan.answer(plan, question_id: "Q-2", selected: ["O-1"], note: "")
    corrected = Plan.answer(plan, question_id: "Q-1", selected: ["O-2"], note: "", adaptive: true)

    refute corrected.dig("answers", "Q-1").key?("conditions")
    assert_equal plan.dig("answers", "Q-2"), corrected.dig("answers", "Q-2")
    source = Sources.build(plan: corrected, source_digest: DIGEST, adaptive: true).first
    assert_equal "selected", source.fetch("disposition")
    refute source.key?("choice_conditions")
    assert_equal "O-2", corrected.dig("answers", "Q-1", "selected").sole
  end

  def test_foreign_or_unselected_condition_and_unsafe_text_are_rejected
    plan = fixture
    [
      { "O-3" => "Only if tests pass" },
      { "O-1" => "x" * (Condition::MAX_LENGTH + 1) },
      { "O-1" => "line 1\\nline 2" }
    ].each do |conditions|
      assert_raises(Plan::Invalid) do
        Plan.answer(plan, question_id: "Q-1", selected: ["O-1"], note: "",
          conditions: conditions, adaptive: true)
      end
    end
  end
end
