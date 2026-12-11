require "minitest/autorun"
require_relative "../../../app/services/guided_discovery/plan"
require_relative "../../../app/services/guided_discovery/quality"
require_relative "../../../app/services/guided_discovery/choice_cardinality"

class ChoiceCardinalityTest < Minitest::Test
  Policy = GuidedDiscovery::ChoiceCardinality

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
end
