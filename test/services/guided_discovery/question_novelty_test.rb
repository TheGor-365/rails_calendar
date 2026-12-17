require "minitest/autorun"
require_relative "../../../app/services/guided_discovery/plan"
require_relative "../../../app/services/guided_discovery/question_novelty"

class QuestionNoveltyTest < Minitest::Test
  Policy = GuidedDiscovery::QuestionNovelty

  def card(id, text, criterion = "identity:professions")
    { "id" => id, "text" => text, "criterion_id" => criterion, "options" => [{ "label" => "private choice" }] }
  end

  def proposal(text, options = ["Photography", "Tailoring"])
    { "questions" => [{ "text" => text, "options" => options }] }
  end

  def test_detects_normalized_question_and_option_duplicates_without_rewriting
    plan = { "questions" => [card("Q-1", "Какие   услуги?")], "answers" => {} }
    before = Marshal.dump(plan)
    assert_raises(Policy::Invalid) { Policy.validate!(plan, proposal(" КАКИЕ услуги？ ")) }
    assert_raises(Policy::Invalid) { Policy.validate!(plan, proposal("Which methods?", ["Portrait photography", "Portrait  photography"])) }
    assert Policy.validate!(plan, proposal("Which languages?", ["C++", "C#"]))
    assert_equal before, Marshal.dump(plan)
  end

  def test_rejects_batch_duplicates_and_preserves_meaningful_internal_punctuation
    plan = { "questions" => [] }
    assert_raises(Policy::Invalid) do
      Policy.validate!(plan, "questions" => proposal("What work?").fetch("questions") + proposal("what  work").fetch("questions"))
    end
    assert Policy.validate!(plan, "questions" => proposal("C++ experience?").fetch("questions") + proposal("C# experience?").fetch("questions"))
  end

  def test_provider_history_is_bounded_prioritizes_targets_and_excludes_answers
    plan = { "questions" => [card("Q-1", "Relevant prior question?")] +
      30.times.map { |i| card("Q-#{i + 2}", "Other prior #{i}?", "finance:payment") },
      "answers" => { "Q-1" => { "note" => "private answer" } } }
    context = { "targets" => [{ "criterion_id" => "identity:professions" }] }
    before = Marshal.dump([plan, context])
    input = Policy.provider_input(context, plan: plan, max_bytes: 1_500)
    result = JSON.parse(input)
    assert_equal Policy::VERSION, result.fetch("question_novelty_version")
    rows = result.fetch("prior_questions")
    assert_equal "Q-1", rows.first.fetch("id")
    assert_operator rows.size, :<=, Policy::MAX_PRIOR_ROWS
    assert_equal 31 - rows.size, result.fetch("prior_questions_omitted")
    assert_operator input.bytesize, :<=, 1_500
    refute_includes input, "private answer"
    refute_includes input, "private choice"
    assert_equal before, Marshal.dump([plan, context])
  end
end
