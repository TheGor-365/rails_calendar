require "test_helper"

class IntakeContextualEngineeringDraftTest < ActiveSupport::TestCase
  def candidate(id, kind, decision, status: "suggested", revision: 1)
    {
      "id" => id, "source" => { "type" => "contextual_answer", "block_id" => id,
        "revision_id" => 42, "question_id" => "context_v1_block_#{id}",
        "decision_kind" => kind, "answer_revision" => revision, "author_role" => "client" },
      "statement" => "Synthetic #{id}", "status" => status, "client_decision" => decision,
      "client_note" => "", "acceptance_criteria" => [],
      "impact_keys" => InvitationDraft::DecisionCatalog.impacts(kind)
    }
  end

  def compile(rows, receipt: "a" * 64, intake_id: 1)
    Intake::ContextualEngineeringDraft.compile(projection: {
      "version" => "contextual_candidates_v1", "receipt_digest" => receipt,
      "project_type" => "rails_bugfix", "requirements" => rows
    }, intake_id: intake_id, workspace_id: 2)
  end

  test "capacity perturbation invalidates only source-bound units and preserves unrelated fingerprints" do
    capacity = candidate("R-1", "booking_capacity_v1", "single_booking")
    timezone = candidate("R-2", "business_timezone_v1", "specific_timezone", status: "unknown")
    notification = candidate("R-3", "booking_confirmation_v1", "confirmation_ui")
    original = compile([capacity, timezone, notification])
    changed_capacity = candidate("R-1", "booking_capacity_v1", "multiple_seats", status: "unknown", revision: 2)
    limit = candidate("R-4", "booking_seat_limit_v1", "fixed_capacity", status: "unknown")
    current = compile([changed_capacity, timezone, notification, limit], receipt: "b" * 64)
    changes = Intake::ContextualEngineeringDraft.changes(previous: original, current: current)
    assert_equal %w[requirements capacity concurrency acceptance estimate].sort, changes.select { |_, v| v == "stale" }.keys.sort
    assert_equal "unchanged", changes.fetch("time_rules")
    assert_equal "unchanged", changes.fetch("notification")
    assert_equal "unchanged", changes.fetch("rollout")
    units = current.fetch("artifacts").index_by { |unit| unit.fetch("key") }
    assert_equal %w[R-1 R-4], units.fetch("concurrency").fetch("source_refs").pluck("requirement_id")
    assert_equal %w[R-1 R-4], units.fetch("concurrency").fetch("unresolved_requirement_ids")
    assert_equal "unresolved", units.fetch("concurrency").fetch("state")
    assert_equal "not_grounded", units.fetch("rollout").fetch("state")
    assert_empty units.fetch("rollout").fetch("review_steps")
    refute current.fetch("approval_ready")
    assert_equal "private_draft", current.fetch("state")
    reverse = Intake::ContextualEngineeringDraft.changes(previous: current, current: original)
    assert_equal changes, reverse
    assert_equal current, compile([limit, notification, changed_capacity, timezone], receipt: "b" * 64)
    assert_raises(ArgumentError) do
      Intake::ContextualEngineeringDraft.changes(previous: original, current: compile([capacity], intake_id: 99))
    end
  end

  test "untyped source changes conservatively invalidate all affected engineering units" do
    row = candidate("R-1", "booking_capacity_v1", "single_booking").except("impact_keys")
    first = compile([row])
    assert first.fetch("artifacts").drop(1).all? { |unit| unit.fetch("state") == "not_grounded" && unit.fetch("review_steps").empty? }
    second = compile([row.merge("client_note" => "Synthetic scope correction")], receipt: "c" * 64)
    assert Intake::ContextualEngineeringDraft.changes(previous: first, current: second).values.all? { |state| state == "stale" }
    # Receipt digest changes alone do not invalidate unrelated source-bound units.
    assert Intake::ContextualEngineeringDraft.changes(previous: first,
      current: compile([row], receipt: "d" * 64)).values.all? { |state| state == "unchanged" }
  end
end
