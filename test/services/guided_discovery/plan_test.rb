require "test_helper"

class GuidedDiscoveryPlanTest < ActiveSupport::TestCase
  Plan = GuidedDiscovery::Plan

  def proposal(text, options, sources: [], multiple: false)
    { "questions" => [{ "text" => text, "options" => options, "source_ids" => sources, "multiple" => multiple }] }
  end

  test "arbitrary professions and multi-selection do not imply verified claims" do
    empty = Plan.empty(locale: "ru")
    refute Plan.progress(empty).fetch("reviewable")
    first = Plan.append(empty, proposal: proposal("В каких областях вы работаете?", ["Фотография", "Ремонт одежды"], multiple: true), source_ids: [])
    assert_equal "Q-1", Plan.progress(first).fetch("next_question_id")
    answered = Plan.answer(first, question_id: "Q-1", selected: %w[O-2 O-1], note: "")
    assert_equal %w[O-1 O-2], answered.dig("answers", "Q-1", "selected")
    assert Plan.progress(answered).fetch("reviewable")
    refute first.fetch("answers").any?
    second = Plan.append(answered, proposal: proposal("Какие услуги фотографии вы выполняли?", ["Портреты", "Предметная съёмка"], sources: ["Q-1"]), source_ids: [])
    unknown = Plan.answer(second, question_id: "Q-2", selected: ["unknown"], note: "")
    assert_equal 1, Plan.progress(unknown).fetch("unresolved")
    corrected = Plan.answer(unknown, question_id: "Q-1", selected: ["O-2"], note: "")
    assert_equal ["Q-1"], corrected.fetch("questions").map { |q| q.fetch("id") }
    assert_equal 3, corrected.fetch("next_id")
    assert Plan.progress(corrected).fetch("needs_followup")
    refute Plan.progress(corrected).fetch("reviewable")
    assert_equal 2, unknown.fetch("answers").size
  end

  test "rejects untrusted sources repeated questions malformed options and invalid answers" do
    empty = Plan.empty(locale: "en")
    assert_raises(Plan::Invalid) { Plan.append(empty, proposal: proposal("Which tools?", ["Ruby", "Rails"], sources: ["foreign"]), source_ids: []) }
    assert_raises(Plan::Invalid) { Plan.append(empty, proposal: proposal("Which tools?", ["Ruby", " ruby "]), source_ids: []) }
    assert_raises(Plan::Invalid) { Plan.append(empty, proposal: { "questions" => [], "approved" => true }, source_ids: []) }
    plan = Plan.append(empty, proposal: proposal("Which tools?", ["Ruby", "Rails"]), source_ids: [])
    assert_raises(Plan::Invalid) { Plan.append(plan, proposal: proposal("More?", ["A", "B"]), source_ids: []) }
    [["O-99"], %w[O-1 unknown], ["custom"]].each do |choices|
      assert_raises(Plan::Invalid) { Plan.answer(plan, question_id: "Q-1", selected: choices, note: "") }
    end
    answered = Plan.answer(plan, question_id: "Q-1", selected: ["custom"], note: "  Elixir  ")
    assert_equal "Elixir", answered.dig("answers", "Q-1", "note")
    assert_raises(Plan::Invalid) { Plan.append(answered, proposal: proposal("Which tools?", ["A", "B"]), source_ids: []) }
    assert_raises(Plan::Invalid) { Plan.answer(plan, question_id: "Q-1", selected: ["delegate"], note: "a" * 201) }
    assert_equal Plan.digest({"b" => 1, "a" => 2}), Plan.digest({"a" => 2, "b" => 1})
  end

  test "monotonic question id cap also bounds future rounds after invalidation" do
    empty = Plan.empty(locale: "en").merge("next_id" => Plan::MAX_ID)
    assert_equal 1, Plan.remaining_capacity(empty)
    plan = Plan.append(empty, proposal: proposal("Final available identifier?", ["One", "Two"]), source_ids: [])
    assert_equal 0, Plan.remaining_capacity(plan)
    assert Plan.progress(plan).fetch("capacity_exhausted")
    refute Plan.progress(plan).fetch("generation_complete")
    answered = Plan.answer(plan, question_id: "Q-#{Plan::MAX_ID}", selected: ["O-1"], note: "")
    assert_raises(Plan::Invalid) { Plan.append(answered, proposal: proposal("Extra?", ["A", "B"]), source_ids: []) }
  end

  test "changing a source invalidates dependent descendants but not unrelated answers" do
    first = Plan.append(Plan.empty(locale: "en"), proposal: proposal("Profession?", ["Developer", "Designer"]), source_ids: [])
    first = Plan.answer(first, question_id: "Q-1", selected: ["O-1"], note: "")
    second = Plan.append(first, proposal: { "questions" => [
      proposal("Framework?", ["Rails", "Phoenix"], sources: ["Q-1"]).fetch("questions").first,
      proposal("Delivery?", ["Remote", "Onsite"]).fetch("questions").first
    ] }, source_ids: [])
    second = Plan.answer(second, question_id: "Q-2", selected: ["O-1"], note: "")
    second = Plan.answer(second, question_id: "Q-3", selected: ["O-1"], note: "")
    third = Plan.append(second, proposal: proposal("Rails version?", ["7", "8"], sources: ["Q-2"]), source_ids: [])
    third = Plan.answer(third, question_id: "Q-4", selected: ["O-2"], note: "")
    corrected = Plan.answer(third, question_id: "Q-1", selected: ["O-2"], note: "")
    assert_equal %w[Q-1 Q-3], corrected.fetch("questions").map { |q| q.fetch("id") }
    assert_equal %w[Q-1 Q-3], corrected.fetch("answers").keys
    assert_equal 5, corrected.fetch("next_id")
  end
end
