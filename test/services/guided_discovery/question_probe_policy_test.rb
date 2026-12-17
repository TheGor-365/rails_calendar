require "test_helper"

class QuestionProbePolicyTest < ActiveSupport::TestCase
  Policy = GuidedDiscovery::QuestionProbePolicy

  def validate(text:, options:, field: "professions", action: "ask", prior: [], sources: [])
    context = { "targets" => [{ "attempt_key" => "target", "field" => field, "action" => action }] }
    proposal = { "questions" => [{ "attempt_key" => "target", "text" => text,
      "options" => options, "source_ids" => sources }] }
    Policy.validate!(context: context, plan: { "questions" => prior }, proposal: proposal)
  end

  def prior_card(text, options, sources = [])
    { "text" => text, "options" => options.map { |label| { "label" => label } }, "source_ids" => sources }
  end

  test "binary-only inventories fail across supported languages while concrete entries pass" do
    [%w[Yes No], %w[Да Нет], %w[Sí No], %w[Այո Ոչ]].each do |choices|
      assert_raises(Policy::Invalid) { validate(text: "What work?", options: choices) }
    end
    assert validate(text: "What work?", options: ["Photography", "Tailoring"])
    assert validate(text: "What skills?", field: "skill_inventory", options: ["C++", "C#"])
    assert validate(text: "What cases?", field: "case_inventory", options: ["Portrait project", "No completed cases"])
    assert validate(text: "Do you offer refunds?", field: "payment", options: %w[Yes No])
  end

  test "interrogative substitution with identical choices and source set is rejected without mutating history" do
    previous = [prior_card("Which payment model do you use?", ["Hourly", "Fixed"])]
    before = Marshal.dump(previous)
    assert_raises(Policy::Invalid) do
      validate(text: "What payment model do you use?", field: "pricing",
        options: ["Fixed", "Hourly"], prior: previous)
    end
    assert_equal before, Marshal.dump(previous)
    assert validate(text: "What payment timing do you use?", field: "payment",
      options: ["Fixed", "Hourly"], prior: previous)
    assert validate(text: "What payment model do you use?", field: "payment",
      options: ["Fixed", "Hourly"], prior: previous, action: "clarify")
    assert validate(text: "What payment model do you use?", field: "payment",
      options: ["Fixed", "Hourly"], prior: previous, sources: ["Q-9"])
  end

  test "duplicate probes within a round are rejected even when choices are reordered" do
    context = { "targets" => %w[a b].map { |key| { "attempt_key" => key, "field" => "pricing", "action" => "ask" } } }
    proposal = { "questions" => [
      { "attempt_key" => "a", "text" => "Which rate applies?", "options" => %w[Hourly Fixed], "source_ids" => [] },
      { "attempt_key" => "b", "text" => "What rate applies?", "options" => %w[Fixed Hourly], "source_ids" => [] }
    ] }
    assert_raises(Policy::Invalid) { Policy.validate!(context: context, plan: { "questions" => [] }, proposal: proposal) }
  end
end
