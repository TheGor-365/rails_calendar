require "minitest/autorun"
require_relative "../../../app/services/guided_discovery/plan"
require_relative "../../../app/services/guided_discovery/answer_sources"

class ChoiceAssessmentTest < Minitest::Test
  Plan = GuidedDiscovery::Plan
  Sources = GuidedDiscovery::AnswerSources
  DIGEST = "a" * 64

  def fixture
    plan = Plan.append(Plan.empty(locale: "en"), proposal: { "questions" => [
      { "text" => "Which skills?", "multiple" => true, "options" => ["Ruby", "Photography", "Tailoring"], "source_ids" => [] },
      { "text" => "Which unrelated activity?", "multiple" => false, "options" => ["Teaching", "Reading"], "source_ids" => [] }
    ] }, source_ids: [])
    plan.fetch("questions").first["criterion_id"] = "hard_skills:skill_inventory"
    plan = Plan.answer(plan, question_id: "Q-1", selected: %w[O-1 O-2], note: "")
    Plan.answer(plan, question_id: "Q-2", selected: ["O-1"], note: "")
  end

  def save(plan, selected: %w[O-1 O-2], assessments: nil)
    Plan.answer(plan, question_id: "Q-1", selected: selected, note: "", assessments: assessments)
  end

  def assessment(plan)
    plan.dig("answers", "Q-1", "assessment")
  end

  def test_explicit_unset_and_retained_values_without_fabricating_levels
    original = fixture
    refute original.dig("answers", "Q-1").key?("assessment")
    assert_equal original, save(original)
    before = Marshal.dump(original)
    graded = save(original, assessments: { "O-1" => "advanced" })
    assert_equal({ "O-1" => "advanced", "O-2" => nil }, assessment(graded).fetch("values"))
    assert_equal "proficiency", assessment(graded).fetch("dimension")
    assert_equal "owner_self_report", assessment(graded).fetch("provenance")
    assert_equal graded, save(graded)
    assert_equal graded, save(graded, assessments: { "O-1" => "advanced", "O-2" => nil })
    changed = save(graded, selected: %w[O-1 O-3])
    assert_equal({ "O-1" => "advanced", "O-3" => nil }, assessment(changed).fetch("values"))
    cleared = save(changed, selected: %w[O-1 O-3], assessments: { "O-1" => nil })
    assert_equal({ "O-1" => nil, "O-3" => nil }, assessment(cleared).fetch("values"))
    refute save(graded, selected: ["unknown"]).dig("answers", "Q-1").key?("assessment")
    assert_equal before, Marshal.dump(original)
  end

  def test_invalid_values_foreign_unselected_and_sentinel_fail_closed
    plan = fixture
    [{ "O-3" => "basic" }, { "O-99" => "basic" }, { "O-1" => "high" },
      { "O-1" => 100 }, { "O-1" => { "value" => "basic" } }, ["basic"]].each do |bad|
      assert_raises(Plan::Invalid) { save(plan, assessments: bad) }
    end
    assert_raises(Plan::Invalid) { save(plan, selected: ["unknown"], assessments: { "O-1" => "basic" }) }
    assert_raises(Plan::Invalid) do
      Plan.answer(plan, question_id: "Q-2", selected: ["O-1"], note: "", assessments: { "O-1" => "high" })
    end
  end

  def test_applicability_scale_is_distinct_and_projection_is_versioned_self_report
    original = fixture
    original.fetch("questions").first["criterion_id"] = "identity:activities"
    old = Sources.build(plan: original, source_digest: DIGEST)
    changed = save(original, assessments: { "O-1" => "high" })
    projected = Sources.build(plan: changed, source_digest: DIGEST)
    rows = projected.first.fetch("choice_assessments")
    assert_equal %w[Ruby Photography], rows.map { |row| row.fetch("label") }
    assert_equal ["high", nil], rows.map { |row| row.fetch("value") }
    assert_equal ["applicability"], rows.map { |row| row.fetch("dimension") }.uniq
    assert_equal ["owner_self_report"], rows.map { |row| row.fetch("provenance") }.uniq
    assert_equal "self_report_pending_typed_review", projected.first.fetch("status")
    refute_equal old.first.fetch("digest"), projected.first.fetch("digest")
    assert_equal old.last, projected.last
    assert_raises(Plan::Invalid) { save(original, assessments: { "O-1" => "advanced" }) }
    tampered = Marshal.load(Marshal.dump(changed))
    tampered.dig("answers", "Q-1", "assessment")["dimension"] = "proficiency"
    assert_raises(Sources::Invalid) { Sources.build(plan: tampered, source_digest: DIGEST) }
  end

  def test_confidence_is_a_distinct_versioned_self_report_and_not_an_implicit_default
    original = fixture
    original.fetch("questions").first["criterion_id"] = "identity:professions"
    refute original.dig("answers", "Q-1").key?("assessment")
    assert_equal original, save(original)
    graded = save(original, assessments: { "O-1" => "confident" })
    assert_equal "confidence", assessment(graded).fetch("dimension")
    assert_equal GuidedDiscovery::ChoiceAssessment::CONFIDENCE_VERSION, assessment(graded).fetch("version")
    assert_equal({ "O-1" => "confident", "O-2" => nil }, assessment(graded).fetch("values"))
    assert_equal graded, save(graded)
    changed = save(graded, selected: %w[O-1 O-3], assessments: { "O-1" => "uncertain" })
    assert_equal({ "O-1" => "uncertain", "O-3" => nil }, assessment(changed).fetch("values"))
    cleared = save(changed, selected: %w[O-1 O-3], assessments: { "O-1" => nil })
    assert_equal({ "O-1" => nil, "O-3" => nil }, assessment(cleared).fetch("values"))
    refute save(graded, selected: ["unknown"]).dig("answers", "Q-1").key?("assessment")
    %w[advanced high 100].each do |invalid|
      assert_raises(Plan::Invalid) { save(original, assessments: { "O-1" => invalid }) }
    end
    rows = Sources.build(plan: graded, source_digest: DIGEST).first.fetch("choice_assessments")
    assert_equal ["confident", nil], rows.map { |row| row.fetch("value") }
    assert_equal ["confidence"], rows.map { |row| row.fetch("dimension") }.uniq
    assert_equal ["owner_self_report"], rows.map { |row| row.fetch("provenance") }.uniq
    assert_equal [GuidedDiscovery::ChoiceAssessment::CONFIDENCE_VERSION], rows.map { |row| row.fetch("version") }.uniq
    tampered = Marshal.load(Marshal.dump(graded))
    tampered.dig("answers", "Q-1", "assessment")["version"] = GuidedDiscovery::ChoiceAssessment::VERSION
    assert_raises(Sources::Invalid) { Sources.build(plan: tampered, source_digest: DIGEST) }
    assert_equal "confident", assessment(graded).dig("values", "O-1")
  end

  def test_confidence_criterion_policy_keeps_existing_scales_and_unclassified_cards
    policy = GuidedDiscovery::ChoiceAssessment
    assert_equal "confidence", policy.dimension({ "criterion_id" => "identity:specializations", "multiple" => true })
    assert_equal "confidence", policy.dimension({ "criterion_id" => "identity:professions", "multiple" => false })
    assert_nil policy.dimension({ "criterion_id" => "finance:payment", "multiple" => true })
    service_id = "E-#{'c' * 64}"
    assert_equal "applicability", policy.dimension({
      "criterion_id" => "services:service:#{service_id}:capability_refs", "multiple" => false
    })
    assert_nil policy.dimension({ "multiple" => true })
    assert_equal policy::VERSION, assessment(save(fixture, assessments: { "O-1" => "basic" })).fetch("version")
  end

  def test_assessment_only_correction_invalidates_exact_dependent_answer_not_unrelated
    plan = save(fixture, assessments: { "O-1" => "basic" })
    plan = Plan.append(plan, proposal: { "questions" => [
      { "text" => "Dependent question?", "multiple" => false, "options" => %w[A B], "source_ids" => ["Q-1"] }
    ] }, source_ids: [])
    plan = Plan.answer(plan, question_id: "Q-3", selected: ["O-1"], note: "")
    corrected = save(plan, assessments: { "O-1" => "advanced" })
    assert_equal %w[Q-1 Q-2], corrected.fetch("questions").map { |card| card.fetch("id") }
    assert_equal plan.dig("answers", "Q-2"), corrected.dig("answers", "Q-2")
    assert_equal "basic", assessment(plan).dig("values", "O-1")
    assert_equal "advanced", assessment(corrected).dig("values", "O-1")
  end

  def test_capability_refs_applicability_assessment_is_per_selected_skill_and_unset_by_default
    service_id = "E-#{'d' * 64}"
    plan = Plan.append(Plan.empty(locale: "en"), proposal: { "questions" => [
      { "text" => "Which capabilities belong to this service?", "multiple" => false,
        "options" => ["Rails", "Vue"], "source_ids" => [] }
    ] }, source_ids: [])
    plan.fetch("questions").first["criterion_id"] = "services:service:#{service_id}:capability_refs"
    unset = Plan.answer(plan, question_id: "Q-1", selected: %w[O-1 O-2], note: "", adaptive: true)
    refute unset.dig("answers", "Q-1").key?("assessment"),
      "an unset self-assessment must not be fabricated or persisted"
    answered = Plan.answer(unset, question_id: "Q-1", selected: %w[O-1 O-2], note: "",
      assessments: { "O-1" => "high" }, adaptive: true)
    assessment = answered.dig("answers", "Q-1", "assessment")
    assert_equal "applicability", assessment.fetch("dimension")
    assert_equal({ "O-1" => "high", "O-2" => nil }, assessment.fetch("values"))
    source = Sources.build(plan: answered, source_digest: DIGEST, adaptive: true).first
    projected = source.fetch("choice_assessments")
    assert_equal ["applicability"], projected.map { |row| row.fetch("dimension") }.uniq
    assert_equal ["owner_self_report"], projected.map { |row| row.fetch("provenance") }.uniq
    assert_equal ["high", nil], projected.map { |row| row.fetch("value") }
  end

end
