require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class InvitationDraftRevisionTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData

  setup do
    @owner = make_test_owner("revision-owner@example.test")
    @workspace, @profile, @snapshot, = approved_profile_for(@owner)
    @context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace,
      allow_private_classifications: true)
    @draft = @workspace.invitation_draft_sessions.create!(
      creation_key: "c" * 32, title: "Repair Rails form",
      goal: "Restore correct form submission", locale: "ru", state: "ready")
    @payload = { "title" => @draft.title, "blocks" => [{
      "id" => "R-1", "section" => "functions", "status" => "proposed",
      "human" => "Восстановить отправку формы.", "technical" => "Проверить Rails controller и validations.",
      "evidence_ids" => [@context.evidence_ids.first]
    }] }
  end

  test "one immutable row stores both exact file bodies and canonical source" do
    first = nil
    original_lock = @draft.lock_version
    assert_no_difference ["AiSpendEntry.count", "ClientRequestInvitation.count", "ProjectIntake.count"] do
      assert_difference("InvitationDraftRevision.count", 1) { first = persist }
    end
    assert_equal 1, first.number
    assert_equal @snapshot.id, first.professional_context_snapshot_id
    assert_equal @payload, first.reload.package
    assert_equal @context.digest, first.context_digest
    assert_equal InvitationDraft::RevisionWriter.source_digest(@draft.reload), first.source_digest
    assert_operator @draft.lock_version, :>, original_lock
    client = first.document_for("client")
    owner = first.document_for("owner")
    [client, owner].each do |body|
      assert_includes body, first.package_digest
      assert_includes body, "R-1"
      assert_includes body, @payload["blocks"].first["human"]
      assert_includes body, @payload["blocks"].first["technical"]
    end
    assert_operator client.index("Восстановить"), :<, client.index("Проверить")
    assert_operator owner.index("Проверить"), :<, owner.index("Восстановить")
    assert_includes client, "Версия:"
    assert_includes client, "Функции · Предложено"
    assert_equal Digest::SHA256.hexdigest(client), first.client_digest
    assert_equal Digest::SHA256.hexdigest(owner), first.owner_digest
    assert_no_difference "InvitationDraftRevision.count" do
      assert_equal first.id, persist.id
      assert_raises(InvitationDraftSession::Conflict) { persist(revision: original_lock) }
    end
    changed = Marshal.load(Marshal.dump(@payload))
    changed["blocks"].first["technical"] = "Проверить Rails controller и PostgreSQL."
    second = persist(payload: changed)
    assert_equal 2, second.number
    refute_equal first.package_digest, second.package_digest
    assert_equal client, first.reload.document_for("client")
    assert_raises(ActiveRecord::ReadOnlyRecord) { first.update!(owner_document: "changed") }
    assert_raises(ActiveRecord::ReadOnlyRecord) { first.destroy! }
    invalid_pair = first.dup
    invalid_pair.number = 3
    invalid_pair.client_document = "Different content"
    invalid_pair.client_digest = Digest::SHA256.hexdigest(invalid_pair.client_document)
    assert_no_difference "InvitationDraftRevision.count" do
      assert_raises(ActiveRecord::RecordInvalid) { invalid_pair.save! }
    end
  end

  test "invalid payload and rendering failure leave no partial record" do
    invalid = Marshal.load(Marshal.dump(@payload))
    invalid["blocks"].first["evidence_ids"] = ["CAP-foreign"]
    lock = @draft.lock_version
    assert_no_difference "InvitationDraftRevision.count" do
      assert_raises(InvitationDraftSession::Invalid) { persist(payload: invalid) }
      package = InvitationDraft::Protocol::Package.new(@payload, allowed_evidence_ids: @context.evidence_ids)
      package.stub(:documents, ->(**) { raise ArgumentError, "second renderer failed" }) do
        InvitationDraft::Protocol::Package.stub(:new, package) do
          assert_raises(InvitationDraftSession::Invalid) { persist }
        end
      end
    end
    assert_equal lock, @draft.reload.lock_version
  end

  test "stale approved profile and foreign context are rejected" do
    other = make_test_owner("revision-foreign@example.test")
    workspace, = approved_profile_for(other)
    foreign = InvitationDraft::Context.new(owner: other, workspace: workspace, allow_private_classifications: true)
    assert_no_difference "InvitationDraftRevision.count" do
      assert_raises(InvitationDraftSession::Invalid) { persist(context: foreign) }
      approved_profile_for(@owner, version: 2)
      assert_raises(InvitationDraftSession::Invalid) { persist }
    end
  end

  test "delivery preview is exact owner-scoped latest pair without approval or writes" do
    row = persist
    version = @draft.reload.lock_version
    assert_no_difference ["ClientRequestInvitation.count", "AiSpendEntry.count",
      "ProjectIntake.count", "InvitationDraftRevision.count", "ActivityEvent.count"] do
      preview = InvitationDraft::DeliveryPreview.call(owner: @owner, draft: @draft)
      assert_equal({ draft_id: @draft.id, draft_revision: version,
        document_number: row.number, package_digest: row.package_digest,
        client_digest: row.client_digest, locale: row.locale,
        client_document: row.client_document, approval_required: true }, preview)
      assert_equal version, @draft.reload.lock_version
      other = make_test_owner("delivery-foreign@example.test")
      assert_raises(InvitationDraftSession::Invalid) do
        InvitationDraft::DeliveryPreview.call(owner: other, draft: @draft)
      end
    end
  end

  test "delivery preview rejects missing package and stale source or context" do
    assert_raises(InvitationDraftSession::Conflict) do
      InvitationDraft::DeliveryPreview.call(owner: @owner, draft: @draft)
    end
    persist
    @draft.update!(goal: "Changed scope after composition")
    assert_raises(InvitationDraftSession::Conflict) do
      InvitationDraft::DeliveryPreview.call(owner: @owner, draft: @draft)
    end
    persist
    approved_profile_for(@owner, version: 2)
    assert_raises(InvitationDraftSession::Conflict) do
      InvitationDraft::DeliveryPreview.call(owner: @owner, draft: @draft)
    end
  end

  private

  def persist(payload: @payload, context: @context, revision: @draft.reload.lock_version)
    InvitationDraft::RevisionWriter.persist!(draft: @draft, revision: revision, context: context, payload: payload)
  end
end
