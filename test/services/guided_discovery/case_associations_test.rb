require "test_helper"

class GuidedDiscoveryCaseAssociationsTest < ActiveSupport::TestCase
  Links = GuidedDiscovery::CaseAssociations

  def setup
    @case = entity("case", "Garment practice", "Q-1")
    @skill = entity("skill", "Hand stitching", "Q-2")
    @service = entity("service", "Garment alterations", "Q-3")
    @other = entity("skill", "Pattern drafting", "Q-4")
    @plan = { "entities" => [@case, @skill, @service, @other], "reviews" => { "untouched" => true } }
    @sources = @plan.fetch("entities").to_h do |row|
      ref = row.fetch("source_refs").sole
      [ref.fetch("id"), { "kind" => "owner_answer", "active" => true, "digest" => ref.fetch("digest") }]
    end
    @id = @case.fetch("id")
    @skill_id = @skill.fetch("id")
    @service_id = @service.fetch("id")
  end

  def entity(kind, label, source)
    { "id" => GuidedDiscovery::AdaptivePlan.entity_identity(kind, label), "kind" => kind, "label" => label,
      "source_refs" => [{ "id" => source, "digest" => GuidedDiscovery::Plan.digest(source) }] }
  end

  def read(plan = @plan, sources = @sources)
    Links.read(plan: plan, sources: sources, case_id: @id)
  end

  def write(plan = @plan, skills: [@skill_id], services: [@service_id], sources: @sources)
    Links.write(plan: plan, sources: sources, case_id: @id, skill_ids: skills, service_ids: services)
  end

  test "only actual current identity bindings are saved and unchanged selection is idempotent" do
    assert_equal "missing", read.fetch("state")
    assert_equal [@skill_id, @other.fetch("id")].sort, read.dig("options", "skill").map { |row| row.fetch("id") }.sort
    linked = write
    assert_equal @plan, linked.except("case_associations")
    assert_equal [@skill_id, @service_id].sort, read(linked).fetch("selected_ids")
    assert_equal "self_reported", read(linked).fetch("state")
    assert_equal [@skill, @service].map { |target| target.slice("id", "kind", "source_refs") }.sort_by { |ref| ref.fetch("id") },
      linked.dig("case_associations", @id, "targets")
    refute_includes read(linked).to_json, "source_refs"
    assert_equal linked, write(linked)
    assert_equal @plan, write(linked, skills: [], services: [])
    assert_raises(Links::Invalid) { write(skills: [@service_id], services: []) }
    assert_raises(Links::Invalid) { write(skills: [@skill_id, @skill_id]) }
    assert_raises(Links::Invalid) { write(skills: ["E-#{"f" * 64}"]) }
    assert_raises(Links::Invalid) { write(skills: @skill_id) }
    assert_raises(Links::Invalid) { write(skills: [@id]) }
    assert_raises(GuidedDiscovery::CaseSourceLink::UnknownCase) do
      Links.write(plan: @plan, sources: @sources, case_id: @skill_id, skill_ids: [], service_ids: [])
    end
  end

  test "changed target invalidates only its binding and never resurrects on rebind" do
    linked = write
    changed = @sources.deep_dup
    changed.fetch("Q-2")["digest"] = "b" * 64
    assert_equal [@service_id], read(linked, changed).fetch("selected_ids")
    assert_equal "stale", read(linked, changed).fetch("state")
    assert_raises(Links::Invalid) { write(linked, sources: changed) }
    reconciled = Links.reconcile(linked, sources: changed)
    assert_equal [@service_id], read(reconciled).fetch("selected_ids")
    assert_equal "stale", read(reconciled).fetch("state")
    assert_equal reconciled, Links.reconcile(reconciled, sources: @sources)
    assert_equal [@skill_id, @service_id].sort, read(linked).fetch("selected_ids")
    assert_equal "self_reported", read(write(reconciled)).fetch("state")
  end

  test "changed case binding invalidates all links without storing their old source data" do
    linked = write
    changed = @sources.deep_dup
    changed.fetch("Q-1")["active"] = false
    reconciled = Links.reconcile(linked, sources: changed)
    assert_equal [], reconciled.dig("case_associations", @id, "targets")
    refute reconciled.dig("case_associations", @id).key?("case_source_refs")
    assert_raises(GuidedDiscovery::CaseSourceLink::UnknownCase) { read(reconciled, changed) }
    assert_equal "stale", read(reconciled).fetch("state")
    assert_empty read(reconciled).fetch("selected_ids")
    assert_equal "self_reported", read(write(reconciled)).fetch("state")
  end
end
