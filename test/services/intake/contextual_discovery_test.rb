require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class IntakeContextualDiscoveryTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData

  setup do
    @previous_pilot = ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"]
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
    @owner = make_test_owner("ctx-owner-#{SecureRandom.hex(4)}@example.test")
    @workspace, = approved_profile_for(@owner)
    @client = make_test_client("ctx-client-#{SecureRandom.hex(4)}@example.test")
    @foreign = make_test_client("ctx-foreign-#{SecureRandom.hex(4)}@example.test")
    @draft = @workspace.invitation_draft_sessions.create!(
      creation_key: SecureRandom.hex(16), title: "Repair online appointment booking",
      goal: "Private owner hypothesis: not confirmed by client.", locale: "en", state: "ready")
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace, allow_private_classifications: true)
    @row = InvitationDraft::RevisionWriter.persist!(draft: @draft, revision: @draft.lock_version,
      context: context, payload: { "title" => @draft.title, "blocks" => [
        { "id" => "R-1", "section" => "functions", "status" => "proposed",
          "human" => "One booking per available slot.", "technical" => "Investigate concurrent requests.", "evidence_ids" => [] },
        { "id" => "R-2", "section" => "dependencies", "status" => "unknown",
          "human" => "Access to a staging environment is not yet known.", "technical" => "Verify authorized staging access.", "evidence_ids" => [] },
        { "id" => "R-3", "section" => "exclusions", "status" => "excluded",
          "human" => "Online payment is outside the proposed scope.", "technical" => "No payment integration.", "evidence_ids" => [] }
      ] })
    @invitation = InvitationDraft::AddressedDelivery.call(owner: @owner, draft: @draft,
      recipient_id: @client.id, revision: @draft.reload.lock_version, document_number: @row.number,
      package_digest: @row.package_digest, client_digest: @row.client_digest,
      project_type: "rails_bugfix", delivery_key: SecureRandom.hex(16), share_approved: true)
    @intake = OwnerInvitations::Claim.call(invitation: @invitation, client: @client)
    @service = Intake::ContextualDiscovery.new(intake: @intake, client: @client)
  end

  teardown do
    @previous_pilot.nil? ? ENV.delete("RC_LOCAL_CLIENT_REQUESTS_ENABLED") :
      ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = @previous_pilot
  end

  test "recipient plan preserves source facts and does not invent confirmation or expose owner metadata" do
    assert_no_difference ["IntakeAnswer.count", "IntakeAnswerRevision.count", "AiSpendEntry.count"] do
      plan = @service.plan
      assert_equal plan, @service.plan
      assert_equal "rails_bugfix", plan.fetch("project_type")
      questions = plan.fetch("questions")
      assert_equal %w[R-1 R-2 R-3], questions.map { |q| q.dig("source", "block_id") }
      assert_equal "One booking per available slot.", questions.first.fetch("text")
      assert_includes questions.first.fetch("option_ids"), "retain"
      refute_includes questions.second.fetch("option_ids"), "retain"
      assert_includes questions.third.fetch("option_ids"), "retain_exclusion"
      refute_includes plan.to_json, @draft.goal
      refute_includes plan.to_json, @row.owner_digest
      refute_includes plan.to_json, @row.context_digest
      refute_includes plan.to_json, @invitation.token_digest
    end
    assert_raises(ActiveRecord::RecordNotFound) do
      Intake::ContextualDiscovery.new(intake: @intake, client: @foreign)
    end
  end

  test "custom alternative is explicit, versioned and unresolved without rewriting the approved plan" do
    plan = @service.plan
    item = plan.fetch("questions").first
    args = { context_digest: plan.fetch("digest"), question_id: item.fetch("id"), option_id: "custom", base_revision: 0 }
    assert_includes Intake::ContextualDiscovery.selectable_options(item), "custom"
    assert_no_difference ["IntakeAnswer.count", "IntakeAnswerRevision.count"] do
      assert_raises(Intake::ContextualDiscovery::Invalid) { @service.save!(**args, note: " ") }
    end
    answer = @service.save!(**args, note: "Allow a waitlist instead")
    assert_equal ["custom"], answer.selected_options
    assert_equal "Allow a waitlist instead", answer.comment
    assert_equal plan, @service.plan
    assert_equal "custom", @service.review.fetch("questions").first.dig("answer", "option_id")
    assert_no_difference "IntakeAnswerRevision.count" do
      @service.save!(**args, note: "Allow a waitlist instead")
    end
    @service.plan.fetch("questions").drop(1).each do |question|
      @service.save!(context_digest: plan.fetch("digest"), question_id: question.fetch("id"),
        option_id: "delegate", note: "", base_revision: 0)
    end
    @invitation.update!(submitted_at: Time.current)
    projection = Intake::RequirementCandidates.from_submitted_context(intake: @intake, owner: @owner)
    row = projection.fetch("requirements").first
    assert_equal "unknown", row.fetch("status")
    assert_equal "custom", row.fetch("client_decision")
    assert_equal "Allow a waitlist instead", row.fetch("client_note")
    assert_empty row.fetch("acceptance_criteria")
  end

  test "typed answer is versioned, private before submission and exact replay is idempotent" do
    plan = @service.plan
    item = plan.fetch("questions").first
    args = { context_digest: plan.fetch("digest"), question_id: item.fetch("id"),
      option_id: "retain", note: "Duplicate on simultaneous requests.", base_revision: 0 }
    projection = Activity::SavedTaskRevision.for(workspace: @workspace)
    answer = nil
    assert_no_difference "AiSpendEntry.count" do
      assert_difference ["IntakeAnswer.count", "IntakeAnswerRevision.count"], 1 do
        answer = @service.save!(**args)
      end
      assert_no_difference ["IntakeAnswer.count", "IntakeAnswerRevision.count"] do
        assert_equal answer.id, @service.save!(**args).id
      end
    end
    assert_equal ["retain"], answer.reload.selected_options
    assert_equal 1, answer.revision
    snapshot = answer.intake_answer_revisions.find_by!(revision: 1).snapshot
    assert_equal item.fetch("source"), snapshot.fetch("source")
    assert_equal plan.fetch("digest"), snapshot.fetch("context_digest")
    assert_equal "client", snapshot.fetch("author_role")
    refute ProjectIntake.submitted_for_owner.exists?(id: @intake.id)
    assert_equal projection, Activity::SavedTaskRevision.for(workspace: @workspace)
    assert_raises(Intake::ContextualDiscovery::Stale) { @service.save!(**args.merge(option_id: "exclude")) }
    changed = @service.save!(**args.merge(option_id: "unknown", base_revision: 1))
    assert_equal 2, changed.revision
    assert_equal ["retain"], answer.intake_answer_revisions.find_by!(revision: 1).snapshot.fetch("selected_options")
    assert_equal ["unknown"], changed.selected_options
    assert_nil @invitation.reload.submitted_at
  end

  test "rejects forged and stale context, unsupported facts and oversized notes without writes" do
    plan = @service.plan
    args = { context_digest: plan.fetch("digest"), question_id: plan.fetch("questions").second.fetch("id"),
      option_id: "unknown", note: "", base_revision: 0 }
    assert_no_difference ["IntakeAnswer.count", "IntakeAnswerRevision.count", "AiSpendEntry.count"] do
      assert_raises(Intake::ContextualDiscovery::Invalid) { @service.save!(**args.merge(option_id: "retain")) }
      assert_raises(Intake::ContextualDiscovery::Invalid) { @service.save!(**args.merge(question_id: "foreign")) }
      assert_raises(Intake::ContextualDiscovery::Invalid) { @service.save!(**args.merge(note: "x" * 201)) }
      assert_raises(Intake::ContextualDiscovery::Stale) { @service.save!(**args.merge(context_digest: "0" * 64)) }
      assert_raises(Intake::ContextualDiscovery::Stale) { @service.save!(**args.merge(base_revision: 1)) }
    end
  end
  test "review restores only persisted scoped answers and counts explicit decisions without inventing facts" do
    plan = @service.plan
    initial = @service.review
    assert_equal 0, initial.fetch("answered_count")
    assert_equal 3, initial.fetch("question_count")
    assert initial.fetch("questions").all? { |item| item["answer"].nil? }
    item = plan.fetch("questions").second
    @service.save!(context_digest: plan.fetch("digest"), question_id: item.fetch("id"),
      option_id: "delegate", note: "Check authorized staging access.", base_revision: 0)

    assert_no_difference ["IntakeAnswer.count", "IntakeAnswerRevision.count", "AiSpendEntry.count"] do
      review = Intake::ContextualDiscovery.new(intake: @intake.reload, client: @client).review
      assert_equal plan.fetch("digest"), review.fetch("digest")
      assert_equal 1, review.fetch("answered_count")
      assert_equal 3, review.fetch("question_count")
      assert_nil review.fetch("questions").first.fetch("answer")
      assert_equal({ "option_id" => "delegate", "note" => "Check authorized staging access.", "revision" => 1 },
        review.fetch("questions").second.fetch("answer"))
      assert_nil review.fetch("questions").last.fetch("answer")
      refute_includes review.to_json, @draft.goal
    end
  end

  test "review refuses an answer with mismatched revision provenance" do
    plan = @service.plan
    item = plan.fetch("questions").first
    answer = @service.save!(context_digest: plan.fetch("digest"), question_id: item.fetch("id"),
      option_id: "retain", note: "", base_revision: 0)
    revision = answer.intake_answer_revisions.find_by!(revision: 1)
    revision.update_columns(snapshot: revision.snapshot.merge("context_digest" => "f" * 64))
    assert_raises(Intake::ContextualDiscovery::Stale) { @service.review }
  end

  test "submitted contextual candidates retain block and answer lineage without inventing scope or criteria" do
    plan = @service.plan
    decisions = %w[retain delegate retain_exclusion]
    plan.fetch("questions").zip(decisions).each do |item, option|
      @service.save!(context_digest: plan.fetch("digest"), question_id: item.fetch("id"),
        option_id: option, note: option == "delegate" ? "Check staging access." : "", base_revision: 0)
    end
    assert_raises(ActiveRecord::RecordNotFound) do
      Intake::RequirementCandidates.from_submitted_context(intake: @intake, owner: @owner)
    end
    @invitation.update!(submitted_at: Time.current)
    @intake.reload
    assert_raises(ActiveRecord::RecordNotFound) do
      Intake::RequirementCandidates.from_submitted_context(intake: @intake, owner: @foreign)
    end
    assert_no_difference ["IntakeScopeRevision.count", "IntakeRequirementSet.count",
                          "IntakeSpecVersion.count", "AiSpendEntry.count", "ActivityEvent.count"] do
      projection = Intake::RequirementCandidates.from_submitted_context(intake: @intake, owner: @owner)
      assert_equal Intake::ContextualDiscovery.receipt_digest(@service.review), projection.fetch("receipt_digest")
      assert_equal projection, Intake::RequirementCandidates.from_submitted_context(intake: @intake, owner: @owner)
      rows = projection.fetch("requirements")
      assert_equal %w[R-1 R-2 R-3], rows.pluck("id")
      assert_equal %w[suggested unknown excluded], rows.pluck("status")
      assert_equal decisions, rows.pluck("client_decision")
      assert_equal "Check staging access.", rows.second.fetch("client_note")
      assert_equal "One booking per available slot.", rows.first.fetch("statement")
      assert rows.all? { |row| row.fetch("acceptance_criteria").empty? }
      assert rows.all? { |row| row.dig("source", "answer_revision") == 1 && row.dig("source", "revision_id") == @row.id }
      refute_includes projection.to_json, @draft.goal
      refute_includes projection.to_json, @row.owner_digest
    end
  end

  test "B1 explicit typed unknowns preserve other answers when booking capacity changes" do
    draft = @workspace.invitation_draft_sessions.create!(
      creation_key: SecureRandom.hex(16), title: "Fictional booking repair",
      goal: "Private owner hypothesis", locale: "en", state: "ready")
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace, allow_private_classifications: true)
    definitions = [
      ["functions", "booking_capacity_v1", "How many bookings can one slot accept?"],
      ["dependencies", "business_timezone_v1", "Which business timezone should booking use?"],
      ["functions", "booking_confirmation_v1", "How should a successful booking be confirmed?"],
      ["dependencies", "staging_access_v1", "Is an authorized test environment available?"],
      ["risks", "reproduction_evidence_v1", "Can the reported duplication be reproduced?"]
    ]
    blocks = definitions.each_with_index.map do |(section, kind, human), index|
      { "id" => "R-#{index + 1}", "section" => section, "status" => "unknown",
        "human" => human, "technical" => "Confirm before implementation.",
        "evidence_ids" => [], "decision_kind" => kind }
    end
    blocks << { "id" => "R-6", "section" => "exclusions", "status" => "excluded",
      "human" => "No online payment.", "technical" => "No payment integration.", "evidence_ids" => [] }
    row = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version,
      context: context, payload: { "title" => draft.title, "blocks" => blocks })
    invitation = InvitationDraft::AddressedDelivery.call(owner: @owner, draft: draft,
      recipient_id: @client.id, revision: draft.reload.lock_version, document_number: row.number,
      package_digest: row.package_digest, client_digest: row.client_digest, project_type: "rails_bugfix",
      delivery_key: SecureRandom.hex(16), share_approved: true)
    intake = OwnerInvitations::Claim.call(invitation: invitation, client: @client)
    service = Intake::ContextualDiscovery.new(intake: intake, client: @client)
    plan = service.plan
    decisions = %w[single_booking specific_timezone delegate staging_available reproduction_available retain_exclusion]
    questions = plan.fetch("questions")
    assert_equal definitions.map { |_, kind, _| kind }, questions.first(5).map { |q| q.dig("source", "decision_kind") }
    assert_no_difference "AiSpendEntry.count" do
      questions.zip(decisions).each do |item, option|
        service.save!(context_digest: plan.fetch("digest"), question_id: item.fetch("id"),
          option_id: option, note: option == "specific_timezone" ? "Europe/Yerevan" : "", base_revision: 0)
      end
      initial = service.review
      assert_equal 6, initial.fetch("answered_count")
      first = questions.first
      assert_raises(Intake::ContextualDiscovery::Invalid) do
        service.save!(context_digest: plan.fetch("digest"), question_id: first.fetch("id"),
          option_id: "confirmation_ui", note: "", base_revision: 1)
      end
      service.save!(context_digest: plan.fetch("digest"), question_id: first.fetch("id"),
        option_id: "multiple_seats", note: "", base_revision: 1)
      updated = service.review
      assert_equal initial.fetch("questions").drop(1), updated.fetch("questions").drop(1)
      refute_equal Intake::ContextualDiscovery.receipt_digest(initial), Intake::ContextualDiscovery.receipt_digest(updated)
      assert_equal 2, updated.fetch("questions").first.dig("answer", "revision")
      assert_raises(ActiveRecord::RecordNotFound) do
        Intake::RequirementCandidates.from_submitted_context(intake: intake, owner: @owner)
      end
      invitation.update!(submitted_at: Time.current)
      projection = Intake::RequirementCandidates.from_submitted_context(intake: intake.reload, owner: @owner)
      capacity = projection.fetch("requirements").first
      assert_equal "multiple_seats", capacity.fetch("client_decision")
      assert_equal "unknown", capacity.fetch("status")
      assert_equal %w[capacity concurrency acceptance estimate], capacity.fetch("impact_keys")
      assert_match(/\A[0-9a-f]{64}\z/, capacity.fetch("decision_digest"))
      assert_equal "Europe/Yerevan", projection.fetch("requirements").second.fetch("client_note")
      assert_equal "unknown", projection.fetch("requirements").third.fetch("status")
      assert_equal "excluded", projection.fetch("requirements").last.fetch("status")
    end
  end

  test "multiple acceptance choices are canonical, exclusive, revisioned and source traced" do
    draft = @workspace.invitation_draft_sessions.create!(
      creation_key: SecureRandom.hex(16), title: "Fictional booking acceptance",
      goal: "Private owner hypothesis", locale: "en", state: "ready")
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace, allow_private_classifications: true)
    row = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version, context: context,
      payload: { "title" => draft.title, "blocks" => [{ "id" => "R-1", "section" => "acceptance", "status" => "unknown",
        "human" => "Which booking scenarios should acceptance cover?", "technical" => "Review evidence before agreeing tests.",
        "evidence_ids" => [], "decision_kind" => "booking_acceptance_v1" }] })
    invitation = InvitationDraft::AddressedDelivery.call(owner: @owner, draft: draft, recipient_id: @client.id,
      revision: draft.reload.lock_version, document_number: row.number, package_digest: row.package_digest,
      client_digest: row.client_digest, project_type: "rails_bugfix", delivery_key: SecureRandom.hex(16), share_approved: true)
    intake = OwnerInvitations::Claim.call(invitation: invitation, client: @client)
    service = Intake::ContextualDiscovery.new(intake: intake, client: @client)
    plan = service.plan
    question = plan.fetch("questions").first
    assert_equal "multiple", question.fetch("mode")
    args = { context_digest: plan.fetch("digest"), question_id: question.fetch("id"), note: "", base_revision: 0 }
    assert_no_difference ["IntakeAnswer.count", "IntakeAnswerRevision.count", "AiSpendEntry.count"] do
      [[], %w[unknown valid_booking], %w[unknown delegate], %w[valid_booking valid_booking], %w[invalid_booking forged]].each do |values|
        assert_raises(Intake::ContextualDiscovery::Invalid) { service.save!(**args, option_ids: values) }
      end
      assert_raises(Intake::ContextualDiscovery::Invalid) { service.save!(**args, option_id: "valid_booking") }
      assert_raises(Intake::ContextualDiscovery::Invalid) { service.save!(**args, option_id: "valid_booking", option_ids: ["valid_booking"]) }
    end
    answer = service.save!(**args, option_ids: %w[concurrent_booking valid_booking])
    assert_equal %w[valid_booking concurrent_booking], answer.selected_options
    assert_no_difference "IntakeAnswerRevision.count" do
      assert_equal answer.id, service.save!(**args, option_ids: %w[valid_booking concurrent_booking]).id
    end
    initial = service.review
    assert_equal %w[valid_booking concurrent_booking], initial.fetch("questions").first.dig("answer", "option_ids")
    assert_raises(Intake::ContextualDiscovery::Stale) { service.save!(**args, option_ids: ["delegate"]) }
    service.save!(**args.merge(base_revision: 1), option_ids: ["delegate"])
    delegated = service.review
    refute_equal Intake::ContextualDiscovery.receipt_digest(initial), Intake::ContextualDiscovery.receipt_digest(delegated)
    assert_equal ["delegate"], delegated.fetch("questions").first.dig("answer", "option_ids")
    assert_equal %w[valid_booking concurrent_booking], answer.intake_answer_revisions.find_by!(revision: 1).snapshot.fetch("selected_options")
    service.save!(**args.merge(base_revision: 2), option_ids: %w[valid_booking invalid_booking occupied_slot concurrent_booking])
    invitation.update!(submitted_at: Time.current)
    projection = Intake::RequirementCandidates.from_submitted_context(intake: intake.reload, owner: @owner)
    requirement = projection.fetch("requirements").first
    assert_equal %w[valid_booking invalid_booking occupied_slot concurrent_booking], requirement.fetch("client_decisions")
    assert_equal "suggested", requirement.fetch("status")
    assert_empty requirement.fetch("acceptance_criteria")
    assert_equal 3, requirement.dig("source", "answer_revision")
  end

  test "conditional capacity followup activates, invalidates only its own answer and preserves revision history" do
    draft = @workspace.invitation_draft_sessions.create!(
      creation_key: SecureRandom.hex(16), title: "Fictional booking capacity",
      goal: "Private owner hypothesis", locale: "en", state: "ready")
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace, allow_private_classifications: true)
    blocks = [
      { "id" => "R-1", "section" => "functions", "status" => "unknown", "human" => "How many bookings per slot?",
        "technical" => "Clarify capacity.", "evidence_ids" => [], "decision_kind" => "booking_capacity_v1" },
      { "id" => "R-2", "section" => "functions", "status" => "unknown", "human" => "How is capacity determined?",
        "technical" => "Confirm limit.", "evidence_ids" => [], "decision_kind" => "booking_seat_limit_v1", "depends_on" => "R-1" },
      { "id" => "R-3", "section" => "exclusions", "status" => "excluded", "human" => "No online payment.",
        "technical" => "No payment integration.", "evidence_ids" => [] }
    ]
    row = InvitationDraft::RevisionWriter.persist!(draft: draft, revision: draft.lock_version, context: context,
      payload: { "title" => draft.title, "blocks" => blocks })
    invite = InvitationDraft::AddressedDelivery.call(owner: @owner, draft: draft, recipient_id: @client.id,
      revision: draft.reload.lock_version, document_number: row.number, package_digest: row.package_digest,
      client_digest: row.client_digest, project_type: "rails_bugfix", delivery_key: SecureRandom.hex(16), share_approved: true)
    intake = OwnerInvitations::Claim.call(invitation: invite, client: @client)
    service = Intake::ContextualDiscovery.new(intake: intake, client: @client)
    plan = service.plan
    parent, child, unrelated = plan.fetch("questions")
    args = { context_digest: plan.fetch("digest"), note: "", base_revision: 0 }
    assert_equal %w[R-1 R-3], service.review.fetch("questions").map { |q| q.dig("source", "block_id") }
    assert_raises(Intake::ContextualDiscovery::Stale) { service.save!(**args, question_id: child.fetch("id"), option_id: "fixed_capacity") }
    service.save!(**args, question_id: unrelated.fetch("id"), option_id: "retain_exclusion")
    service.save!(**args, question_id: parent.fetch("id"), option_id: "multiple_seats")
    active = service.review
    assert_equal 3, active.fetch("question_count")
    dependent = active.fetch("questions").second
    token = dependent.fetch("dependency_digest")
    assert_raises(Intake::ContextualDiscovery::Stale) { service.save!(**args, question_id: child.fetch("id"), option_id: "fixed_capacity") }
    answer = service.save!(**args.merge(note: "4"), question_id: child.fetch("id"), option_id: "fixed_capacity", dependency_digest: token)
    assert_equal 3, service.review.fetch("answered_count")
    original_unrelated = service.review.fetch("questions").last
    service.save!(**args.merge(base_revision: 1), question_id: parent.fetch("id"), option_id: "single_booking")
    assert_equal 2, service.review.fetch("question_count")
    assert_equal 2, service.review.fetch("answered_count")
    service.save!(**args.merge(base_revision: 2), question_id: parent.fetch("id"), option_id: "multiple_seats")
    updated = service.review
    assert_equal original_unrelated, updated.fetch("questions").last
    assert_equal 2, updated.fetch("answered_count")
    dependent = updated.fetch("questions").second
    assert_nil dependent.fetch("answer")
    assert_equal 1, dependent.fetch("base_revision")
    refute_equal token, dependent.fetch("dependency_digest")
    assert_raises(Intake::ContextualDiscovery::Stale) do
      service.save!(**args.merge(base_revision: 1), question_id: child.fetch("id"), option_id: "fixed_capacity", dependency_digest: token)
    end
    assert_equal "4", answer.intake_answer_revisions.find_by!(revision: 1).snapshot.fetch("comment")
    service.save!(**args.merge(base_revision: 1, note: "4"), question_id: child.fetch("id"),
      option_id: "fixed_capacity", dependency_digest: dependent.fetch("dependency_digest"))
    assert_equal 2, answer.reload.revision
    assert_equal 3, service.review.fetch("answered_count")
    invite.update!(submitted_at: Time.current)
    projection = Intake::RequirementCandidates.from_submitted_context(intake: intake.reload, owner: @owner)
    assert_equal %w[R-1 R-2 R-3], projection.fetch("requirements").pluck("id")
    assert_equal dependent.fetch("dependency_digest"), projection.fetch("requirements").second.dig("source", "dependency_digest")
    assert_equal "unknown", projection.fetch("requirements").second.fetch("status")
  end

  test "submitted or corrupted source cannot be changed" do
    plan = @service.plan
    args = { context_digest: plan.fetch("digest"), question_id: plan.fetch("questions").first.fetch("id"),
      option_id: "retain", note: "", base_revision: 0 }
    assert_no_difference ["IntakeAnswer.count", "IntakeAnswerRevision.count", "AiSpendEntry.count"] do
      @invitation.update_columns(approved_document_digest: "f" * 64)
      assert_raises(InvitationDraftRevision::IntegrityError) { @service.save!(**args) }
      @invitation.update_columns(approved_document_digest: @row.client_digest, submitted_at: Time.current)
      assert_raises(Intake::ContextualDiscovery::Stale) { @service.save!(**args) }
    end
  end
end
