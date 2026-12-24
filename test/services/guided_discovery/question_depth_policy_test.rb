require "test_helper"

class QuestionDepthPolicyTest < ActiveSupport::TestCase
  Policy = GuidedDiscovery::QuestionDepthPolicy

  def validate(text:, options:, criterion: "hard_skills:skill:E-test:autonomy", field: "autonomy",
    action: "ask", prior: [], sources: [])
    context = { "targets" => [{ "attempt_key" => "target", "criterion_id" => criterion,
      "field" => field, "action" => action }] }
    proposal = { "questions" => [{ "attempt_key" => "target", "text" => text,
      "options" => options, "source_ids" => sources }] }
    Policy.validate!(context: context, plan: { "questions" => prior }, proposal: proposal)
  end

  def card(text, options, sources = [])
    { "text" => text, "options" => options.map { |label| { "label" => label } }, "source_ids" => sources }
  end

  test "generic assent and filler cannot answer a skill dimension or inventory across locales" do
    [["Yes", "No", "Not sure"], ["Да", "Нет", "Не знаю"], ["Sí", "No", "Tal vez"],
      ["Այո", "Ոչ", "Չգիտեմ"]].each do |choices|
      assert_raises(Policy::Invalid) { validate(text: "Skill autonomy?", options: choices) }
      assert_raises(Policy::Invalid) do
        validate(text: "Professional skills?", options: choices,
          criterion: "hard_skills:skill_inventory", field: "skill_inventory")
      end
    end
    assert validate(text: "Is the previous answer still accurate?", options: %w[Yes No], action: "clarify")
    assert validate(text: "Do you accept a deposit?", options: %w[Yes No], criterion: "finance:payment", field: "payment")
  end

  test "concrete task autonomy evidence and limits work for booking fixes another stack and non IT" do
    assert validate(text: "How do you investigate duplicate bookings?",
      options: ["Independently reproduce concurrent requests and inspect constraints",
        "Use AI assistance to design a regression test", "Evaluate unfamiliar locking first"])
    assert validate(text: "How do you diagnose Vue rendering issues?",
      options: ["Inspect reactive state independently", "Use AI-assisted component analysis", "Evaluate custom renderer first"])
    assert validate(text: "What lighting tasks do you handle on location?",
      options: ["Adjust a single-light setup independently", "Evaluate mixed light before committing", "Work with an assistant"])
    assert validate(text: "What evidence do you have for on-location portraits?", field: "evidence",
      criterion: "hard_skills:skill:E-photo:evidence", options: ["Portfolio images with permission", "No completed projects"])
    assert validate(text: "Which limits apply?", field: "limits", criterion: "hard_skills:skill:E-photo:limits",
      options: ["Avoid large events", "Studio only"])
  end

  test "localized interrogative paraphrases with identical choices and sources are rejected" do
    pairs = [
      ["Какие задачи доступны?", "Какие именно задачи доступны?", ["API", "Тесты"]],
      ["¿Qué tareas realizas?", "¿Cuáles tareas realizas?", ["Retratos", "Edición"]],
      ["Ի՞նչ աշխատանք եք կատարում?", "Ո՞ր աշխատանք եք կատարում?", ["Լուսանկար", "Մշակում"]]
    ]
    pairs.each do |old_text, new_text, choices|
      previous = [card(old_text, choices)]
      before = Marshal.dump(previous)
      assert_raises(Policy::Invalid) { validate(text: new_text, options: choices.reverse, prior: previous) }
      assert validate(text: new_text, options: choices.reverse, prior: previous, sources: ["Q-9"])
      assert validate(text: new_text, options: choices.reverse, prior: previous, action: "clarify")
      assert_equal before, Marshal.dump(previous)
    end
    assert validate(text: "Which C# tasks?", options: ["Debugging", "Testing"],
      prior: [card("Which C++ tasks?", ["Debugging", "Testing"])])
  end
end
