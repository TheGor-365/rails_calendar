require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class ProfessionalDiscoveryEventsTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData

  setup do
    @owner = make_test_owner("discovery-events@example.test")
    @other = make_test_owner("discovery-events-other@example.test")
    @workspace = @owner.create_owner_workspace!
    @foreign = @other.create_owner_workspace!
    @profile = @workspace.create_professional_profile!
    @service = OwnerIntelligence::ProfessionalDiscovery.new(owner: @owner, profile: @profile)
    @source = @service.read.fetch("source_digest")
    @proposal = { "questions" => [{ "text" => "Private fictional occupation?", "options" => ["Tailoring", "Photography"], "multiple" => false, "source_ids" => [] }] }
  end

  def first_round
    @service.append_round!(source_digest: @source, base_revision: 0, locale: "en", proposal: @proposal)
  end

  test "canonical save atomically writes content-free events and replay is idempotent" do
    before = Activity::SavedTaskRevision.for(workspace: @workspace)
    row = nil
    assert_difference ["ProfessionalDiscoveryRevision.count", "ActivityEvent.count", "DomainOutboxEvent.count"], 1 do
      row = first_round
    end
    event = @workspace.activity_events.find_by!(subject_type: "ProfessionalDiscoveryRevision", subject_id: row.id)
    envelope = DomainOutboxEvent.find_by!(source_type: "ProfessionalDiscoveryRevision", source_id: row.id)
    assert_equal "profile_discovery_saved", event.kind
    assert_equal({ "version" => row.version }, event.metadata)
    assert_equal row.version, envelope.source_version
    refute_includes event.attributes.to_json, @proposal["questions"].first["text"]
    refute_includes envelope.attributes.to_json, row.source_digest
    assert_not_equal before, Activity::SavedTaskRevision.for(workspace: @workspace)
    assert Activity::Inbox.visible_for(owner: @owner).exists?(id: event.id)
    refute Activity::Inbox.visible_for(owner: @other).exists?(id: event.id)
    assert_equal Rails.application.routes.url_helpers.owner_practice_path(workflow: "profile_discovery", revision_id: row.id),
      Activity::Presenter.display(event).fetch(:path)
    assert_no_difference ["ActivityEvent.count", "AiSpendEntry.count", "ProfessionalDiscoveryRevision.count"] do
      assert_equal({ attempted: 1, delivered: 1, failed: 0 }, DomainOutbox::Replayer.run!(workspace: @workspace))
      assert_equal({ attempted: 0, delivered: 0, failed: 0 }, DomainOutbox::Replayer.run!(workspace: @workspace))
    end
    assert_equal "delivered", envelope.reload.state
  end

  test "failed transaction leaves no revision event or envelope" do
    assert_no_difference ["ProfessionalDiscoveryRevision.count", "ActivityEvent.count", "DomainOutboxEvent.count"] do
      ProfessionalDiscoveryRevision.transaction(requires_new: true) do
        first_round
        raise ActiveRecord::Rollback
      end
    end
  end

  test "foreign envelope cannot project private discovery or mutate canonical data" do
    row = first_round
    foreign_event = DomainOutboxEvent.create!(workspace: @foreign,
      source_type: "ProfessionalDiscoveryRevision", source_id: row.id, source_version: row.version,
      kind: "profile_discovery_saved", occurred_at: row.created_at, state: "pending")
    assert_no_difference ["ActivityEvent.count", "ProfessionalDiscoveryRevision.count", "AiSpendEntry.count"] do
      assert_equal({ attempted: 1, delivered: 0, failed: 1 }, DomainOutbox::Replayer.run!(workspace: @foreign))
    end
    assert_equal "failed", foreign_event.reload.state
    assert_empty @foreign.activity_events
  end

  test "identical answer replay does not produce duplicate event" do
    first_round
    args = { source_digest: @source, base_revision: 1, question_id: "Q-1", selected: ["O-1"], note: "Private fictional note" }
    assert_difference ["ProfessionalDiscoveryRevision.count", "ActivityEvent.count", "DomainOutboxEvent.count"], 1 do
      first = @service.save_answer!(**args)
      assert_equal first.id, @service.save_answer!(**args).id
    end
    refute_includes @workspace.activity_events.pluck(:title, :metadata).to_json, "Private fictional note"
  end
end
