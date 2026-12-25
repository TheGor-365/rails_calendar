require "test_helper"

class QuestionWillingnessPolicyTest < ActiveSupport::TestCase
  Policy = GuidedDiscovery::QuestionWillingnessPolicy

  def target(key, field: "willingness", action: "ask")
    { "attempt_key" => key, "criterion_id" => "hard_skills:skill:E-booking:#{field}",
      "field" => field, "action" => action, "choice_cardinality" => "contextual" }
  end

  test "localized willingness choices are exclusive and independent from ability and existing reviews" do
    %w[en ru hy es].each do |locale|
      context = { "locale" => locale, "targets" => [target("w"), target("a", field: "autonomy"), target("r", action: "clarify")] }
      old = Marshal.dump(context)
      assert Policy.applicable?(context)
      packet = Policy.provider_context(context)
      choices = packet.fetch("willingness_options")
      assert_equal GuidedDiscovery::Quality::WILLINGNESS, choices.map { |choice| choice.fetch("mode") }
      labels = choices.map { |choice| choice.fetch("label") }
      assert_equal 4, labels.uniq.size
      assert labels.all? { |label| label.valid_encoding? && label.length.between?(1, 180) }
      assert_equal %w[single contextual contextual], packet.fetch("targets").map { |row| row.fetch("choice_cardinality") }
      assert_equal old, Marshal.dump(context)
      good = { "attempt_key" => "w", "options" => labels, "multiple" => false }
      assert Policy.validate!(context: context, proposal: { "questions" => [good,
        { "attempt_key" => "a", "options" => %w[Independent Supervised], "multiple" => false },
        { "attempt_key" => "r", "options" => %w[Yes No], "multiple" => false }] })
      [good.merge("multiple" => true), good.merge("options" => labels.reverse), good.merge("options" => labels.first(3)),
        good.merge("options" => %w[Beginner Advanced])].each do |bad|
        assert_raises(Policy::Invalid) { Policy.validate!(context: context, proposal: { "questions" => [bad] }) }
      end
      refute Policy.applicable?({ "locale" => locale, "targets" => [target("r", action: "clarify"), target("a", field: "autonomy")] })
    end
  end
end
