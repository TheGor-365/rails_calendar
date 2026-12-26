require "minitest/autorun"
require_relative "../../../app/services/guided_discovery/plan"
require_relative "../../../app/services/guided_discovery/source_disposition"

class GuidedDiscoverySourceDispositionTest < Minitest::Test
  def rows
    [
      { "answer" => { "id" => "Q-1", "digest" => "a" * 64 } },
      { "answer" => { "id" => "Q-2", "digest" => "b" * 64 } },
      { "answer" => { "id" => "Q-3", "digest" => "c" * 64 } }
    ]
  end

  def candidates = [{ "source_ids" => ["Q-1"] }]
  def entities = [{ "source_ids" => ["Q-1"] }]
  def sources
    { "Q-1" => { "digest" => "a" * 64, "active" => true },
      "Q-2" => { "digest" => "b" * 64, "active" => true },
      "Q-3" => { "digest" => "c" * 64, "active" => true } }
  end

  def dispositions
    [
      { "source_id" => "Q-1", "disposition" => "facts_proposed", "reason" => "Supports the proposed identity.", "related_source_ids" => [] },
      { "source_id" => "Q-2", "disposition" => "duplicate", "reason" => "Repeats the first source.", "related_source_ids" => ["Q-1"] },
      { "source_id" => "Q-3", "disposition" => "needs_clarification", "reason" => "The answer is materially ambiguous.", "related_source_ids" => [] }
    ]
  end

  def test_projects_complete_exact_coverage_with_immutable_source_refs_and_pending_owner_review
    result = GuidedDiscovery::SourceDisposition.prepare(rows: rows, candidates: candidates,
      entities: entities, dispositions: dispositions, sources: sources)
    assert_equal %w[Q-1 Q-2 Q-3], result.map { |row| row.dig("source_ref", "id") }
    assert_equal "proposed", result.first.fetch("state")
    assert_equal "a" * 64, result.first.dig("source_ref", "digest")
    assert_equal "Q-1", result[1].fetch("related_source_refs").sole.fetch("id")
    assert_equal 3, result.map { |row| row.fetch("id") }.uniq.size
  end

  def test_rejects_missing_duplicate_foreign_and_malformed_source_dispositions
    invalid = [
      dispositions.drop(1),
      dispositions + [dispositions.first],
      [dispositions.first, dispositions.second, dispositions.last.merge("source_id" => "Q-9")],
      [dispositions.first, dispositions.second.merge("related_source_ids" => ["Q-2"]), dispositions.last]
    ]
    invalid.each do |rows_with_dispositions|
      assert_raises(ArgumentError) do
        GuidedDiscovery::SourceDisposition.prepare(rows: rows, candidates: candidates,
          entities: entities, dispositions: rows_with_dispositions, sources: sources)
      end
    end
  end

  def test_candidate_sources_must_be_facts_proposed_and_every_facts_proposed_source_must_be_cited
    wrong = dispositions.map { |row| row.merge("disposition" => row["source_id"] == "Q-1" ? "no_material_fact" : row["disposition"]) }
    assert_raises(ArgumentError) do
      GuidedDiscovery::SourceDisposition.prepare(rows: rows, candidates: candidates, entities: entities, dispositions: wrong, sources: sources)
    end
    wrong = dispositions.map { |row| row.merge("disposition" => row["source_id"] == "Q-2" ? "facts_proposed" : row["disposition"]) }
    assert_raises(ArgumentError) do
      GuidedDiscovery::SourceDisposition.prepare(rows: rows, candidates: candidates, entities: entities, dispositions: wrong, sources: sources)
    end
  end

  def test_projects_conflict_and_exclusion_as_explicit_non_fact_states
    decisions = [
      dispositions.first,
      { "source_id" => "Q-2", "disposition" => "conflict", "reason" => "Contradicts the first source.", "related_source_ids" => ["Q-1"] },
      { "source_id" => "Q-3", "disposition" => "excluded", "reason" => "Owner does not want this source used.", "related_source_ids" => [] }
    ]
    result = GuidedDiscovery::SourceDisposition.prepare(rows: rows, candidates: candidates,
      entities: entities, dispositions: decisions, sources: sources)

    assert_equal "conflict", result[1].fetch("disposition")
    assert_equal ["Q-1"], result[1].fetch("related_source_refs").map { |ref| ref.fetch("id") }
    assert_equal "excluded", result[2].fetch("disposition")
    assert_empty result[2].fetch("related_source_refs")
  end

  def test_duplicate_and_conflict_relations_must_point_to_a_facts_proposed_source
    invalid = dispositions.map { |row| row.merge("related_source_ids" => row["source_id"] == "Q-2" ? ["Q-3"] : row["related_source_ids"]) }
    assert_raises(ArgumentError) do
      GuidedDiscovery::SourceDisposition.prepare(rows: rows, candidates: candidates, entities: entities, dispositions: invalid, sources: sources)
    end
  end

  def test_rejects_unsupported_relation_fields_and_unsafe_reason_text
    invalid = dispositions.map { |row| row.merge("reason" => "  ") }
    assert_raises(ArgumentError) do
      GuidedDiscovery::SourceDisposition.prepare(rows: rows, candidates: candidates, entities: entities, dispositions: invalid, sources: sources)
    end
    invalid = dispositions.map { |row| row.merge("related_source_ids" => row["source_id"] == "Q-3" ? ["Q-1"] : row["related_source_ids"]) }
    assert_raises(ArgumentError) do
      GuidedDiscovery::SourceDisposition.prepare(rows: rows, candidates: candidates, entities: entities, dispositions: invalid, sources: sources)
    end
  end
end
