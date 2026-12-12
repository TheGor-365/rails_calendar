require "minitest/autorun"
require_relative "../../../app/services/guided_discovery/answer_sources"

class GuidedDiscoveryAnswerSourcesTest < Minitest::Test
  Sources = GuidedDiscovery::AnswerSources
  DIGEST = "a" * 64

  def plan
    { "version" => "guided_discovery_v1", "questions" => [
      { "id" => "Q-1", "text" => "Profession?", "multiple" => true,
        "options" => [{ "id" => "O-1", "label" => "Photography" }, { "id" => "O-2", "label" => "Tailoring" }], "answer_sources" => {} },
      { "id" => "Q-2", "text" => "Methods?", "multiple" => false,
        "options" => [{ "id" => "O-1", "label" => "Manual" }], "answer_sources" => {} }
    ], "answers" => { "Q-1" => { "selected" => %w[O-1 O-2], "note" => "Studio and repairs" },
      "Q-2" => { "selected" => ["custom"], "note" => "Digital workflow" } } }
  end

  def project(value = plan, digest = DIGEST)
    Sources.build(plan: value, source_digest: digest)
  end

  def test_labels_notes_and_nonconfirming_provenance
    first, second = project
    assert_equal %w[Photography Tailoring], first.fetch("selected_labels")
    assert_equal "Studio and repairs", first.fetch("note")
    assert_equal "legacy_owner_answer", first.fetch("kind")
    assert_equal "self_report_pending_typed_review", first.fetch("status")
    assert_equal "custom", second.fetch("disposition")
    assert_empty second.fetch("selected_labels")
    assert_equal "Digital workflow", second.fetch("note")
    assert_empty project(nil)
  end

  def test_fingerprint_stability_and_scope_binding
    original = project
    changed = plan
    changed["answers"]["Q-2"]["note"] = "Different"
    assert_equal original.first, project(changed).first
    refute_equal original.last.fetch("digest"), project(changed).last.fetch("digest")
    refute_equal original.first.fetch("digest"), project(plan, "b" * 64).first.fetch("digest")
    assert_equal original, project(plan)
  end

  def test_unknown_and_unanswered_are_not_claims
    value = plan
    value["answers"]["Q-1"] = { "selected" => ["unknown"], "note" => "" }
    value["answers"].delete("Q-2")
    row = project(value).fetch(0)
    assert_equal "unknown", row.fetch("disposition")
    assert_empty row.fetch("selected_labels")
    assert_equal 1, project(value).size
  end

  def test_invalid_or_stale_data_rejected
    value = plan
    value["questions"][1]["answer_sources"] = { "Q-1" => "b" * 64 }
    assert_raises(Sources::Invalid) { project(value) }
    value = plan
    value["answers"]["Q-1"]["selected"] = ["O-99"]
    assert_raises(Sources::Invalid) { project(value) }
    value = plan
    value["answers"]["foreign"] = value["answers"]["Q-1"]
    assert_raises(Sources::Invalid) { project(value) }
    assert_raises(Sources::Invalid) { project(plan, "invalid") }
    assert_raises(Sources::Invalid) { project(plan.merge("version" => "other")) }
  end
end
