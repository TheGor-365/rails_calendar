require "test_helper"

class QuestionAutonomyPolicyTest < ActiveSupport::TestCase
  Policy = GuidedDiscovery::QuestionAutonomyPolicy

  def target(key, field: "autonomy", action: "ask", skill: "E-booking")
    { "attempt_key" => key, "criterion_id" => "hard_skills:skill:#{skill}:#{field}",
      "field" => field, "action" => action, "choice_cardinality" => "contextual" }
  end

  test "all canonical delivery conditions are distinct localized single choices without changing other targets" do
    %w[en ru hy es].each do |locale|
      original = { "locale" => locale, "targets" => [target("booking"), target("portrait", skill: "E-portrait"),
        target("level", field: "level"), target("review", action: "clarify")] }
      before = Marshal.dump(original)
      assert Policy.applicable?(original)
      packet = Policy.provider_context(original)
      options = packet.fetch("autonomy_options")
      assert_equal GuidedDiscovery::Quality::AUTONOMY, options.map { |row| row.fetch("mode") }
      labels = options.map { |row| row.fetch("label") }
      assert_equal 5, labels.uniq.size
      assert labels.all? { |label| label.length.between?(1, 180) && label.valid_encoding? }
      assert_equal %w[single single contextual contextual], packet.fetch("targets").map { |row| row.fetch("choice_cardinality") }
      assert_equal before, Marshal.dump(original)
      questions = [
        { "attempt_key" => "booking", "text" => "Repairing duplicate bookings", "options" => labels, "multiple" => false },
        { "attempt_key" => "portrait", "text" => "Outdoor portrait lighting", "options" => labels, "multiple" => false },
        { "attempt_key" => "review", "options" => %w[Yes No], "multiple" => false },
        { "attempt_key" => "level", "options" => %w[Basic Advanced], "multiple" => false }
      ]
      assert Policy.validate!(context: original, proposal: { "questions" => questions })
      [questions.first.merge("multiple" => true), questions.first.merge("options" => labels.first(4)),
        questions.first.merge("options" => labels.reverse), questions.first.merge("options" => %w[Basic Advanced]),
        questions.first.merge("options" => labels[0, 4] + [labels.first])].each do |invalid|
        assert_raises(Policy::Invalid) { Policy.validate!(context: original, proposal: { "questions" => [invalid] }) }
      end
      assert Policy.validate!(context: original, proposal: { "questions" => [] })
    end
  end

  test "non autonomy and existing claim review batches do not require a new contract" do
    context = { "locale" => "en", "targets" => [target("level", field: "level"),
      target("review", action: "resolve_conflict")] }
    refute Policy.applicable?(context)
    assert Policy.validate!(context: context, proposal: { "questions" => [
      { "attempt_key" => "review", "options" => %w[Yes No], "multiple" => false }
    ] })
  end
end
