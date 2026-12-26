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

  def dispositions
    [
      { "source_id" => "Q-1", "disposition" => "facts_proposed", "reason" => "Supports the proposed identity.", "related_source_ids" => [] },
      { "source_id" => "Q-2", "disposition" => "duplicate", "reason" => "Repeats the first source.", "related_source_ids" => ["Q-1"] },
      { "source_id" => "Q-3", "disposition" => "needs_clarification", "reason" => "The answer is materially ambiguous.", "related_source_ids" => [] }
    ]
  end

  test "projects complete exact coverage with immutable source refs and pending owner review" do
    result = GuidedDiscovery::SourceDisposition.prepare(rows: rows, candidates: candidates,
      entities: entities, dispositions: dispositions)
    assert_equal %w[Q-1 Q-2 Q-3], result.map { |row| row.dig("source_ref", "id") }
    assert_equal "proposed", result.first.fetch("state")
    assert_equal "a" * 64, result.first.dig("source_ref", "digest")
    assert_equal "Q-1", result.second.fetch("related_source_refs").sole.fetch("id")
    assert_equal 3, result.map { |row| row.fetch("id") }.uniq.size
  end

  test "rejects missing duplicate foreign and malformed source dispositions" do
    invalid = [
      dispositions.drop(1),
      dispositions + [dispositions.first],
      [dispositions.first, dispositions.second, dispositions.last.merge("source_id" => "Q-9")],
      [dispositions.first, dispositions.second.merge("related_source_ids" => ["Q-2"]), dispositions.last]
    ]
    invalid.each do |rows_with_dispositions|
      assert_raises(ArgumentError) do
        GuidedDiscovery::SourceDisposition.prepare(rows: rows, candidates: candidates,
          entities: entities, dispositions: rows_with_dispositions)
      end
    end
  end

  test "candidate sources must be facts proposed and every facts proposed source must be cited" do
    wrong = dispositions.map { |row| row.merge("disposition" => row["source_id"] == "Q-1" ? "no_material_fact" : row["disposition"]) }
    assert_raises(ArgumentError) do
      GuidedDiscovery::SourceDisposition.prepare(rows: rows, candidates: candidates, entities: entities, dispositions: wrong)
    end
    wrong = dispositions.map { |row| row.merge("disposition" => row["source_id"] == "Q-2" ? "facts_proposed" : row["disposition"]) }
    assert_raises(ArgumentError) do
      GuidedDiscovery::SourceDisposition.prepare(rows: rows, candidates: candidates, entities: entities, dispositions: wrong)
    end
  end

  test "duplicate and conflict relations must point to a facts-proposed source" do
    invalid = dispositions.map { |row| row.merge("related_source_ids" => row["source_id"] == "Q-2" ? ["Q-3"] : row["related_source_ids"]) }
    assert_raises(ArgumentError) do
      GuidedDiscovery::SourceDisposition.prepare(rows: rows, candidates: candidates, entities: entities, dispositions: invalid)
    end
  end

  test "rejects unsupported relation fields and unsafe reason text" do
    invalid = dispositions.map { |row| row.merge("reason" => "  ") }
    assert_raises(ArgumentError) do
      GuidedDiscovery::SourceDisposition.prepare(rows: rows, candidates: candidates, entities: entities, dispositions: invalid)
    end
    invalid = dispositions.map { |row| row.merge("related_source_ids" => row["source_id"] == "Q-3" ? ["Q-1"] : row["related_source_ids"]) }
    assert_raises(ArgumentError) do
      GuidedDiscovery::SourceDisposition.prepare(rows: rows, candidates: candidates, entities: entities, dispositions: invalid)
    end
  end
end
