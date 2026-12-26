require "test_helper"

class GuidedDiscoveryAssortmentTest < ActiveSupport::TestCase
  Plan = GuidedDiscovery::AdaptivePlan
  Legacy = GuidedDiscovery::Plan
  Assortment = GuidedDiscovery::Assortment
  DIGEST = "a" * 64

  def source_map(plan, overrides: {})
    Plan.legacy_sources(plan, source_digest: DIGEST).merge("A-1" => {
      "kind" => "artifact", "digest" => "c" * 64, "active" => true }).merge(overrides)
  end

  def build(plan, revision: 5)
    Assortment.build(plan: plan, sources: source_map(plan), source_revision: revision,
      source_digest: DIGEST, revision_digest: "b" * 64)
  end

  def setup
    old = Legacy.append(Legacy.empty(locale: "en"), proposal: { "questions" => [
      { "text" => "Which professional work?", "multiple" => false, "options" => ["Portrait photography", "Tailoring"], "source_ids" => [] },
      { "text" => "Which scope and case?", "multiple" => false, "options" => ["Studio portraits", "Outdoor portraits"], "source_ids" => [] }
    ] }, source_ids: [])
    old = Legacy.answer(old, question_id: "Q-1", selected: ["O-1"], note: "")
    old = Legacy.answer(old, question_id: "Q-2", selected: ["O-1"], note: "")
    @plan = Plan.start(legacy: old, locale: "en")
  end

  def register(plan, kind, label, source = "Q-1")
    Plan.register(plan, declarations: [{ "kind" => kind, "label" => label, "source_ids" => [source] }], sources: source_map(plan))
  end

  def entity(plan, kind)
    plan.fetch("entities").find { |row| row.fetch("kind") == kind }.fetch("id")
  end

  def fact(criterion, value, source = "Q-1", state = "confirmed", reason = nil)
    { "criterion_id" => criterion, "proposed_state" => state, "value" => value, "reason" => reason,
      "source_ids" => Array(source) }
  end

  def accept(plan, candidates, sources: source_map(plan))
    draft = Plan.draft(plan, candidates: candidates, sources: sources, source_revision: 5,
      source_digest: DIGEST, revision_digest: "b" * 64)
    Plan.apply_review(plan, draft: draft, sources: sources, expected_digest: draft.fetch("digest"),
      actor_id: 7, decisions: draft.fetch("candidates").to_h { |row| [row.fetch("id"), "accept"] })
  end

  test "no invented catalogue from legacy answers or skills alone and stable deduplicated private identities" do
    blank = build(@plan)
    assert_empty blank.fetch("services")
    assert_empty blank.fetch("cases")
    refute blank.fetch("publication_allowed")
    plan = register(@plan, "skill", "Portrait lighting")
    plan = register(plan, "skill", "  PORTRAIT lighting  ")
    data = build(plan)
    assert_equal 1, data.fetch("skills").size
    assert_equal "evaluate_first", data.fetch("skills").sole.fetch("mode")
    assert_empty data.fetch("services")
    assert_equal data, build(plan)
    assert_equal "missing", data.dig("inventory", "services:service_inventory", "status")
  end

  test "typed linked skills service scope and case evidence are private candidates not publication" do
    plan = register(@plan, "skill", "Portrait lighting")
    plan = register(plan, "service", "Studio portrait session", "Q-2")
    plan = register(plan, "case", "Studio practice session", "Q-2")
    skill = entity(plan, "skill")
    service = entity(plan, "service")
    kase = entity(plan, "case")
    prefix = "hard_skills:skill:#{skill}:"
    sp = "services:service:#{service}:"
    cp = "portfolio:case:#{kase}:"
    plan = accept(plan, [
      fact(prefix + "level", "independent"), fact(prefix + "autonomy", "independent"),
      fact(prefix + "willingness", "actively_offer"), fact(prefix + "complexity", "One studio subject"),
      fact(prefix + "recency", "Current practice"), fact(prefix + "methods", ["Lighting setup"]),
      fact(prefix + "limits", "No event coverage"), fact(prefix + "evidence", "Practice sample", "A-1", "supported"),
      fact(sp + "outcome", "Portrait session", "Q-2"), fact(sp + "capability_refs", [skill], "Q-2"),
      fact(sp + "scope", "One subject", "Q-2"), fact(sp + "exclusions", nil, "Q-2", "excluded", "No events"),
      fact(sp + "prerequisites", "Studio access", "Q-2"), fact(sp + "inputs", ["Brief"], "Q-2"),
      fact(sp + "deliverables", ["Portraits"], "Q-2"), fact(sp + "acceptance", "Agreed selection", "Q-2"),
      fact(sp + "pricing", nil, "Q-2", "quote_only", "After brief"),
      fact(cp + "contribution", "Lighting setup", "Q-2"), fact(cp + "outcome", "Practice images", "Q-2"),
      fact(cp + "sharing_rights", nil, "Q-2", "excluded", "No sharing permission")
    ])
    data = build(plan)
    assert_equal "direct", data.fetch("skills").sole.fetch("mode")
    offer = data.fetch("services").sole
    assert_equal "direct", offer.fetch("mode")
    assert_equal [skill], offer.fetch("linked_skill_ids")
    assert_equal "quote_only", offer.dig("facts", "pricing", "state")
    assert_nil offer.dig("facts", "pricing", "value")
    assert_equal "private_only", data.fetch("cases").sole.fetch("state")
    assert_equal "missing", data.dig("policy", "finance:payment", "status")
    assert_equal "private", data.fetch("visibility")
    refute data.fetch("publication_allowed")
    changed = Plan.answer(plan, question_id: "Q-1", selected: ["O-2"], note: "")
    current = build(changed, revision: 6)
    assert_equal "stale", current.fetch("skills").sole.fetch("mode")
    assert_equal "stale", current.fetch("services").sole.fetch("mode")
    assert_nil current.fetch("skills").sole.fetch("label")
    assert_nil current.fetch("skills").sole.dig("facts", "level", "value")
    assert_equal "private_only", current.fetch("cases").sole.fetch("state")
    assert_equal "direct", build(plan).fetch("services").sole.fetch("mode")

    # Legacy paid/candidate projections remain unchanged, while a newly
    # versioned skill cannot be treated as directly deliverable without
    # reviewing its professional association.
    refute build(plan).fetch("skills").sole.fetch("facts").key?("profession_refs")
    marked = register(plan, "profession", "Photographer", "Q-2")
    scoped = build(marked)
    assert_equal "missing", scoped.fetch("skills").sole.dig("facts", "profession_refs", "status")
    assert_includes scoped.fetch("skills").sole.fetch("gaps"), prefix + "profession_refs"
    assert_equal "conditional", scoped.fetch("skills").sole.fetch("mode")
    assert_equal "conditional", scoped.fetch("services").sole.fetch("mode")
    assert_equal "direct", build(plan).fetch("services").sole.fetch("mode")
  end

  test "rebinding a reviewed profession makes only its linked delivery path stale" do
    plan = register(@plan, "profession", "Photographer")
    plan = register(plan, "profession", "Designer")
    plan = register(plan, "profession", "Developer")
    declarations = (1..12).map do |number|
      { "kind" => "skill", "label" => "Studio technique #{number}", "source_ids" => ["Q-2"] }
    end
    plan = Plan.register(plan, declarations: declarations, sources: source_map(plan))
    roles = plan.fetch("entities").select { |row| row.fetch("kind") == "profession" }.sort_by { |row| row.fetch("label") }
    skills = plan.fetch("entities").select { |row| row.fetch("kind") == "skill" }
    plan = accept(plan, [fact("identity:professions", roles.pluck("id")),
      fact("hard_skills:skill_inventory", skills.pluck("id"), "Q-2")])
    target = nil
    100.times do
      args = { sources: source_map(plan), source_revision: 5, source_digest: DIGEST }
      targets = Plan.projection(plan, **args).dig("planning", "targets")
      target = targets.find { |row| row.fetch("criterion_id").end_with?(":profession_refs") }
      break if target || targets.empty?
      plan = Plan.append(plan, proposal: { "questions" => [] }, **args)
    end
    assert target
    criterion = target.fetch("criterion_id")
    skill = criterion.split(":")[2]
    question = target.slice("criterion_id", "attempt_key").merge("multiple" => true,
      "text" => "Which professions use this studio technique?", "options" => roles.pluck("label"), "source_ids" => [])
    plan = Plan.append(plan, proposal: { "questions" => [question] }, sources: source_map(plan),
      source_revision: 5, source_digest: DIGEST)
    id = plan.fetch("questions").last.fetch("id")
    plan = Plan.answer(plan, question_id: id, selected: ["O-1", "O-2"], note: "")
    linked_roles = roles.first(2)
    plan = accept(plan, [fact(criterion, linked_roles.pluck("id"), id)])
    plan = register(plan, "service", "Studio session", "Q-2")
    plan = accept(plan, [fact("services:service:#{entity(plan, "service")}:capability_refs", [skill], "Q-2")])
    original = build(plan)
    assert_equal linked_roles.pluck("id").sort, original.fetch("skills").find { |row| row.fetch("id") == skill }.dig("facts", "profession_refs", "value").sort
    assert_equal "evaluate_first", original.fetch("services").sole.fetch("mode")
    unrelated = roles.last
    assert_equal original.fetch("services"), build(register(plan, "profession", unrelated.fetch("label"), "Q-2")).fetch("services")

    changed = build(register(plan, "profession", linked_roles.first.fetch("label"), "Q-2"))
    assert_equal "stale", changed.fetch("services").sole.fetch("mode")
    assert_equal [skill], changed.fetch("skills").select { |row| row.fetch("mode") == "stale" }.pluck("id")
    assert_equal({ skill => "stale" }, changed.fetch("services").sole.fetch("skill_modes"))
    refute changed.fetch("publication_allowed")
  end

  test "reviewed autonomy modes remain separate in private skill and linked service delivery classification" do
    plan = register(@plan, "skill", "Portrait lighting")
    plan = register(plan, "service", "Studio portrait session", "Q-2")
    skill = entity(plan, "skill")
    service = entity(plan, "service")
    prefix = "hard_skills:skill:#{skill}:"
    sp = "services:service:#{service}:"
    facts = [
      fact(prefix + "level", "advanced"), fact(prefix + "willingness", "actively_offer"),
      fact(prefix + "complexity", "One studio subject"), fact(prefix + "recency", "Current practice"),
      fact(prefix + "methods", ["Lighting setup"]), fact(prefix + "limits", "No event coverage"),
      fact(prefix + "evidence", "Practice sample", "A-1", "supported"),
      fact(sp + "outcome", "Portrait session", "Q-2"), fact(sp + "capability_refs", [skill], "Q-2"),
      fact(sp + "scope", "One subject", "Q-2"), fact(sp + "exclusions", nil, "Q-2", "excluded", "No events"),
      fact(sp + "prerequisites", "Studio access", "Q-2"), fact(sp + "inputs", ["Brief"], "Q-2"),
      fact(sp + "deliverables", ["Portraits"], "Q-2"), fact(sp + "acceptance", "Agreed selection", "Q-2"),
      fact(sp + "pricing", nil, "Q-2", "quote_only", "After brief")
    ]
    { "independent" => "direct", "ai_assisted" => "conditional", "evaluate_first" => "evaluate_first",
      "supervised" => "conditional", "excluded" => "excluded" }.each do |autonomy, expected|
      reviewed = accept(plan, facts + [fact(prefix + "autonomy", autonomy)])
      data = build(reviewed)
      assert_equal autonomy, data.fetch("skills").sole.dig("facts", "autonomy", "value")
      assert_equal expected, data.fetch("skills").sole.fetch("mode")
      assert_equal expected, data.fetch("services").sole.dig("skill_modes", skill)
      assert_equal expected, data.fetch("services").sole.fetch("mode")
      refute data.fetch("publication_allowed")
    end
  end

  test "commercial willingness keeps active, conditional and excluded modes distinct" do
    plan = register(@plan, "skill", "Rails delivery")
    skill = entity(plan, "skill")
    prefix = "hard_skills:skill:#{skill}:"
    base = [
      fact(prefix + "level", "advanced"),
      fact(prefix + "autonomy", "independent"),
      fact(prefix + "complexity", "Bounded Rails changes"),
      fact(prefix + "recency", "Current practice"),
      fact(prefix + "methods", ["Rails and PostgreSQL"]),
      fact(prefix + "limits", "No infrastructure migration"),
      fact(prefix + "evidence", "Reviewed project sample", "A-1", "supported")
    ]

    {
      "actively_offer" => "direct",
      "consider" => "conditional",
      "only_if_simple" => "conditional",
      "not_interested" => "excluded"
    }.each do |willingness, expected|
      reviewed = accept(plan, base + [fact(prefix + "willingness", willingness)])
      row = build(reviewed).fetch("skills").sole
      assert_equal willingness, row.dig("facts", "willingness", "value")
      assert_equal expected, row.fetch("mode"), "unexpected delivery mode for #{willingness}"
      refute build(reviewed).fetch("publication_allowed")
    end
  end

  test "autonomy and commercial willingness precedence is conservative and deterministic" do
    plan = register(@plan, "skill", "Rails delivery")
    skill = entity(plan, "skill")
    prefix = "hard_skills:skill:#{skill}:"
    base = [
      fact(prefix + "level", "advanced"),
      fact(prefix + "complexity", "Bounded Rails changes"),
      fact(prefix + "recency", "Current practice"),
      fact(prefix + "methods", ["Rails and PostgreSQL"]),
      fact(prefix + "limits", "No infrastructure migration"),
      fact(prefix + "evidence", "Reviewed project sample", "A-1", "supported")
    ]

    cases = {
      ["independent", "actively_offer"] => "direct",
      ["independent", "consider"] => "conditional",
      ["independent", "only_if_simple"] => "conditional",
      ["independent", "not_interested"] => "excluded",
      ["ai_assisted", "actively_offer"] => "conditional",
      ["supervised", "actively_offer"] => "conditional",
      ["evaluate_first", "actively_offer"] => "evaluate_first",
      ["excluded", "actively_offer"] => "excluded",
      ["excluded", "consider"] => "excluded",
      ["independent", "not_interested"] => "excluded"
    }

    cases.each do |(autonomy, willingness), expected|
      reviewed = accept(plan, base + [
        fact(prefix + "autonomy", autonomy),
        fact(prefix + "willingness", willingness)
      ])
      row = build(reviewed).fetch("skills").sole
      assert_equal expected, row.fetch("mode"),
        "unexpected mode for autonomy=#{autonomy}, willingness=#{willingness}"
      assert_equal autonomy, row.dig("facts", "autonomy", "value")
      assert_equal willingness, row.dig("facts", "willingness", "value")
      refute build(reviewed).fetch("publication_allowed")
    end
  end

  test "conflicting reviewed autonomy willingness and evidence never resolve by arrival order or promote service" do
    plan = register(@plan, "skill", "Rails delivery")
    plan = register(plan, "service", "Bounded Rails implementation", "Q-2")
    skill = entity(plan, "skill")
    service = entity(plan, "service")
    prefix = "hard_skills:skill:#{skill}:"
    sp = "services:service:#{service}:"
    sources = source_map(plan, overrides: {
      "Q-2" => source_map(plan).fetch("Q-2").merge("selected_labels" => ["Reviewed sample"])
    })

    # Each declaration is individually valid and explicitly reviewed in a
    # separate revision. The aggregate must retain the conflict.
    plan = accept(plan, [fact(prefix + "level", "advanced"),
      fact(prefix + "autonomy", "independent"),
      fact(prefix + "willingness", "actively_offer"),
      fact(prefix + "complexity", "Bounded Rails changes"),
      fact(prefix + "recency", "Current practice"),
      fact(prefix + "methods", ["Rails and PostgreSQL"]),
      fact(prefix + "limits", "No infrastructure migration")], sources: sources)
    plan = accept(plan, [fact(prefix + "autonomy", "excluded", "Q-2"),
      fact(prefix + "willingness", "not_interested", "Q-2")], sources: sources)
    plan = accept(plan, [fact(prefix + "evidence", "Reviewed sample", ["Q-1", "A-1"], "supported")],
      sources: sources)
    plan = accept(plan, [fact(prefix + "evidence", "Reviewed sample", "Q-2")], sources: sources)

    plan = accept(plan, [
      fact(sp + "outcome", "Bounded implementation", "Q-2"),
      fact(sp + "capability_refs", [skill], "Q-2"),
      fact(sp + "scope", "One bounded change", "Q-2"),
      fact(sp + "exclusions", nil, "Q-2", "excluded", "No infrastructure migration"),
      fact(sp + "prerequisites", "Repository access", "Q-2"),
      fact(sp + "inputs", ["Acceptance criteria"], "Q-2"),
      fact(sp + "deliverables", ["Reviewed code change"], "Q-2"),
      fact(sp + "acceptance", "Agreed tests pass", "Q-2"),
      fact(sp + "pricing", nil, "Q-2", "quote_only", "After scope review")
    ], sources: sources)

    data = build(plan)
    row = data.fetch("skills").sole
    %w[autonomy willingness evidence].each do |field|
      assert_equal "contradictory", row.dig("facts", field, "status"),
        "conflicting #{field} declarations must remain unresolved"
    end
    assert_equal "evaluate_first", row.fetch("mode")
    offer = data.fetch("services").sole
    assert_equal "evaluate_first", offer.fetch("mode")
    assert_equal({ skill => "evaluate_first" }, offer.fetch("skill_modes"))
    refute data.fetch("publication_allowed")
  end

  test "learning levels and conflicting recency cannot promote a skill or linked service" do
    plan = register(@plan, "skill", "Rails delivery")
    skill = entity(plan, "skill")
    prefix = "hard_skills:skill:#{skill}:"
    sources = source_map(plan, overrides: {
      "Q-2" => source_map(plan).fetch("Q-2").merge("selected_labels" => ["Not practiced recently"])
    })
    base = [
      fact(prefix + "autonomy", "independent"),
      fact(prefix + "willingness", "actively_offer"),
      fact(prefix + "complexity", "Bounded Rails changes"),
      fact(prefix + "methods", ["Rails and PostgreSQL"]),
      fact(prefix + "limits", "No infrastructure migration"),
      fact(prefix + "evidence", "Reviewed project sample", "A-1", "supported")
    ]

    %w[learning basic].each do |level|
      reviewed = accept(plan, base + [
        fact(prefix + "level", level),
        fact(prefix + "recency", "Current practice")
      ], sources: sources)
      row = build(reviewed).fetch("skills").sole
      assert_equal "evaluate_first", row.fetch("mode"),
        "#{level} proficiency must not be classified as direct delivery"
      refute build(reviewed).fetch("publication_allowed")
    end

    reviewed = accept(plan, base + [
      fact(prefix + "level", "advanced"),
      fact(prefix + "recency", "Recent practice")
    ], sources: sources)
    reviewed = accept(reviewed, [fact(prefix + "recency", "Not practiced recently", "Q-2")],
      sources: sources)
    row = build(reviewed).fetch("skills").sole
    assert_equal "contradictory", row.dig("facts", "recency", "status")
    assert_equal "conditional", row.fetch("mode")
    refute build(reviewed).fetch("publication_allowed")

    service_plan = register(reviewed, "service", "Bounded Rails implementation", "Q-2")
    service = entity(service_plan, "service")
    sp = "services:service:#{service}:"
    service_plan = accept(service_plan, [
      fact(sp + "outcome", "Bounded implementation", "Q-2"),
      fact(sp + "capability_refs", [skill], "Q-2"),
      fact(sp + "scope", "One bounded change", "Q-2"),
      fact(sp + "exclusions", nil, "Q-2", "excluded", "No infrastructure migration"),
      fact(sp + "prerequisites", "Repository access", "Q-2"),
      fact(sp + "inputs", ["Acceptance criteria"], "Q-2"),
      fact(sp + "deliverables", ["Reviewed code change"], "Q-2"),
      fact(sp + "acceptance", "Agreed tests pass", "Q-2"),
      fact(sp + "pricing", nil, "Q-2", "quote_only", "After scope review")
    ], sources: sources)
    offer = build(service_plan).fetch("services").sole
    assert_equal "conditional", offer.fetch("mode")
    assert_equal({ skill => "conditional" }, offer.fetch("skill_modes"))
    refute build(service_plan).fetch("publication_allowed")
  end

  test "reviewed exact self-reported skill example leaves the linked candidate conditional and private" do
    plan = register(@plan, "skill", "Portrait lighting")
    plan = register(plan, "service", "Studio portrait session", "Q-2")
    skill = entity(plan, "skill")
    service = entity(plan, "service")
    prefix = "hard_skills:skill:#{skill}:"
    sp = "services:service:#{service}:"
    plan = accept(plan, [
      fact(prefix + "level", "advanced"), fact(prefix + "autonomy", "independent"),
      fact(prefix + "willingness", "actively_offer"), fact(prefix + "complexity", "One studio subject"),
      fact(prefix + "recency", "Current practice"), fact(prefix + "methods", ["Lighting setup"]),
      fact(prefix + "limits", "No event coverage"), fact(prefix + "evidence", "Studio portraits", "Q-2"),
      fact(sp + "outcome", "Portrait session", "Q-2"), fact(sp + "capability_refs", [skill], "Q-2"),
      fact(sp + "scope", "One subject", "Q-2"), fact(sp + "exclusions", nil, "Q-2", "excluded", "No events"),
      fact(sp + "prerequisites", "Studio access", "Q-2"), fact(sp + "inputs", ["Brief"], "Q-2"),
      fact(sp + "deliverables", ["Portraits"], "Q-2"), fact(sp + "acceptance", "Agreed selection", "Q-2"),
      fact(sp + "pricing", nil, "Q-2", "quote_only", "After brief")
    ])
    data = build(plan)
    assert_equal "unsupported", data.fetch("skills").sole.dig("facts", "evidence", "status")
    assert_includes data.fetch("skills").sole.fetch("gaps"), prefix + "evidence"
    assert_equal "conditional", data.fetch("skills").sole.fetch("mode")
    assert_equal "conditional", data.fetch("services").sole.fetch("mode")
    refute data.fetch("publication_allowed")
  end

  test "excluded skill blocks linked service and unknown evidence does not invent proof" do
    plan = register(@plan, "skill", "Portrait lighting")
    plan = register(plan, "service", "Studio session", "Q-2")
    skill = entity(plan, "skill")
    service = entity(plan, "service")
    plan = accept(plan, [fact("hard_skills:skill:#{skill}:autonomy", "excluded"),
      fact("services:service:#{service}:capability_refs", [skill], "Q-2")])
    data = build(plan)
    assert_equal "excluded", data.fetch("services").sole.fetch("mode")
    assert_equal "missing", data.fetch("skills").sole.dig("facts", "evidence", "status")
    refute data.fetch("publication_allowed")
  end

  test "mixed linked skill modes classify each multi-skill service conservatively without dropping links" do
    plan = @plan
    skill_modes = {
      "Direct Rails delivery" => "independent",
      "Conditional design support" => "ai_assisted",
      "Excluded legacy integration" => "excluded"
    }
    skills = skill_modes.map do |label, autonomy|
      plan = register(plan, "skill", label)
      id = plan.fetch("entities").find { |row| row.fetch("kind") == "skill" && row.fetch("label") == label }.fetch("id")
      [id, autonomy]
    end.to_h
    plan = Plan.register(plan, declarations: [
      { "kind" => "service", "label" => "Conditional integration", "source_ids" => ["Q-2"] },
      { "kind" => "service", "label" => "Excluded integration", "source_ids" => ["Q-2"] }
    ], sources: source_map(plan))
    service_ids = plan.fetch("entities").select { |row| row.fetch("kind") == "service" }
      .to_h { |row| [row.fetch("label"), row.fetch("id")] }
    direct, conditional, excluded = skills.keys
    facts = []
    skills.each do |skill, autonomy|
      prefix = "hard_skills:skill:#{skill}:"
      facts.concat([
        fact(prefix + "level", "advanced"),
        fact(prefix + "autonomy", autonomy),
        fact(prefix + "willingness", "actively_offer"),
        fact(prefix + "complexity", "Bounded delivery"),
        fact(prefix + "recency", "Current practice"),
        fact(prefix + "methods", ["Reviewed method"]),
        fact(prefix + "limits", "Defined scope"),
        fact(prefix + "evidence", "Reviewed sample", "A-1", "supported")
      ])
    end
    service_links = {
      "Conditional integration" => [direct, conditional],
      "Excluded integration" => [direct, excluded]
    }
    service_links.each do |label, linked_ids|
      prefix = "services:service:#{service_ids.fetch(label)}:"
      facts.concat([
        fact(prefix + "outcome", label, "Q-2"),
        fact(prefix + "capability_refs", linked_ids, "Q-2"),
        fact(prefix + "scope", "Bounded work areas", "Q-2"),
        fact(prefix + "exclusions", nil, "Q-2", "excluded", "Unrelated work excluded"),
        fact(prefix + "prerequisites", "Access supplied", "Q-2"),
        fact(prefix + "inputs", ["Requirements"], "Q-2"),
        fact(prefix + "deliverables", ["Working change"], "Q-2"),
        fact(prefix + "acceptance", "Agreed checks pass", "Q-2"),
        fact(prefix + "pricing", nil, "Q-2", "quote_only", "After scope review")
      ])
    end

    reviewed = accept(plan, facts.first(GuidedDiscovery::EvidenceReview::MAX_BATCH))
    reviewed = accept(reviewed, facts.drop(GuidedDiscovery::EvidenceReview::MAX_BATCH))
    data = build(reviewed)
    offers = data.fetch("services").index_by { |row| row.fetch("label") }
    conditional_offer = offers.fetch("Conditional integration")
    excluded_offer = offers.fetch("Excluded integration")

    assert_equal [direct, conditional].sort, conditional_offer.fetch("linked_skill_ids").sort
    assert_equal({ direct => "direct", conditional => "conditional" }, conditional_offer.fetch("skill_modes"))
    assert_equal "conditional", conditional_offer.fetch("mode")

    assert_equal [direct, excluded].sort, excluded_offer.fetch("linked_skill_ids").sort
    assert_equal({ direct => "direct", excluded => "excluded" }, excluded_offer.fetch("skill_modes"))
    assert_equal "excluded", excluded_offer.fetch("mode")

    refute data.fetch("publication_allowed")
    assert_equal "private", data.fetch("visibility")
  end

  test "conditional choice invalidates only its reviewed fact and cannot promote linked skill or service" do
    plan = register(@plan, "skill", "Rails delivery", "Q-2")
    plan = register(plan, "service", "Bounded Rails implementation", "Q-2")
    skill = entity(plan, "skill")
    service = entity(plan, "service")
    prefix = "hard_skills:skill:#{skill}:"
    service_prefix = "services:service:#{service}:"

    card = plan.fetch("questions").find { |row| row.fetch("id") == "Q-1" }
    card["criterion_id"] = prefix + "autonomy"
    card["text"] = "How independently can you deliver bounded Rails work?"
    card["options"] = [
      { "id" => "O-1", "label" => "Independently when a reproducible test case is supplied" },
      { "id" => "O-2", "label" => "Independently for bounded Rails fixes" }
    ]

    facts = [
      fact(prefix + "level", "advanced", "Q-2"),
      fact(prefix + "autonomy", "independent", "Q-1"),
      fact(prefix + "willingness", "actively_offer", "Q-2"),
      fact(prefix + "complexity", "Bounded Rails changes", "Q-2"),
      fact(prefix + "recency", "Current practice", "Q-2"),
      fact(prefix + "methods", ["Rails and PostgreSQL"], "Q-2"),
      fact(prefix + "limits", "No infrastructure migration", "Q-2"),
      fact(prefix + "evidence", "Reviewed sample", ["Q-2", "A-1"], "supported"),
      fact(service_prefix + "outcome", "Bounded implementation", "Q-2"),
      fact(service_prefix + "capability_refs", [skill], "Q-2"),
      fact(service_prefix + "scope", "One bounded change", "Q-2"),
      fact(service_prefix + "exclusions", nil, "Q-2", "excluded", "No infrastructure migration"),
      fact(service_prefix + "prerequisites", "Repository access", "Q-2"),
      fact(service_prefix + "inputs", ["Acceptance criteria"], "Q-2"),
      fact(service_prefix + "deliverables", ["Reviewed code change"], "Q-2"),
      fact(service_prefix + "acceptance", "Agreed tests pass", "Q-2"),
      fact(service_prefix + "pricing", nil, "Q-2", "quote_only", "After scope review")
    ]
    reviewed = accept(plan, facts)
    assert_equal "satisfied", build(reviewed).fetch("skills").sole.dig("facts", "autonomy", "status")

    conditioned = Plan.answer(reviewed, question_id: "Q-1", selected: ["O-1"], note: "",
      conditions: { "O-1" => "Only when a reproducible test case is supplied" })
    conditioned_data = build(conditioned)
    skill_row = conditioned_data.fetch("skills").sole
    service_row = conditioned_data.fetch("services").sole
    assert_equal "contradictory", skill_row.dig("facts", "autonomy", "status")
    assert_equal "satisfied", skill_row.dig("facts", "level", "status")
    assert_equal "evaluate_first", skill_row.fetch("mode")
    assert_equal "evaluate_first", service_row.fetch("mode")
    assert_equal "evaluate_first", service_row.dig("skill_modes", skill)

    assert_raises(GuidedDiscovery::EvidenceReview::Invalid) do
      accept(conditioned, [fact(prefix + "autonomy", "independent", "Q-1")])
    end

    corrected = Plan.answer(conditioned, question_id: "Q-1", selected: ["O-2"], note: "")
    source = Plan.legacy_sources(corrected, source_digest: DIGEST).fetch("Q-1")
    assert_equal "selected", source.fetch("disposition")
    refute source.key?("choice_conditions")
    corrected_data = build(corrected)
    assert_equal "contradictory", corrected_data.fetch("skills").sole.dig("facts", "autonomy", "status")
    assert_equal "evaluate_first", corrected_data.fetch("skills").sole.fetch("mode")
    assert_equal "evaluate_first", corrected_data.fetch("services").sole.fetch("mode")

    refreshed = accept(corrected, [fact(prefix + "autonomy", "independent", "Q-1")])
    refreshed_data = build(refreshed)
    assert_equal "satisfied", refreshed_data.fetch("skills").sole.dig("facts", "autonomy", "status")
    assert_equal "satisfied", refreshed_data.fetch("skills").sole.dig("facts", "level", "status")
    refute_equal "evaluate_first", refreshed_data.fetch("skills").sole.fetch("mode")
    refute_equal "evaluate_first", refreshed_data.fetch("services").sole.fetch("mode")
    refute refreshed_data.fetch("publication_allowed")
  end


end
