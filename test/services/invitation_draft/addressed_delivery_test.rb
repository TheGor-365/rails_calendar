require "test_helper"
require_relative "../../support/owner_service_catalogue_test_data"

class InvitationDraftAddressedDeliveryTest < ActiveSupport::TestCase
  include OwnerServiceCatalogueTestData

  setup do
    @previous_pilot = ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"]
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
    @owner = make_test_owner("binding-owner@example.test")
    @recipient = make_test_client("binding-recipient@example.test")
    @other = make_test_client("binding-other@example.test")
    @workspace, = approved_profile_for(@owner)
    context = InvitationDraft::Context.new(owner: @owner, workspace: @workspace,
      allow_private_classifications: true)
    @draft = @workspace.invitation_draft_sessions.create!(
      creation_key: "c" * 32, title: "Synthetic repair", goal: "Private synthetic source note",
      locale: "en", state: "ready")
    @row = InvitationDraft::RevisionWriter.persist!(draft: @draft, revision: @draft.lock_version,
      context: context, payload: { "title" => "Synthetic repair", "blocks" => (1..3).map { |n|
        { "id" => "R-#{n}", "section" => "scope", "status" => "proposed",
          "human" => "A" * 500, "technical" => "B" * 500, "evidence_ids" => [] }
      } })
    @arguments = { owner: @owner, draft: @draft, recipient_id: @recipient.id,
      revision: @draft.reload.lock_version, document_number: @row.number,
      package_digest: @row.package_digest, client_digest: @row.client_digest,
      project_type: "rails_bugfix", delivery_key: "a" * 32, share_approved: true }
  end

  teardown do
    ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = @previous_pilot
  end

  test "exact bound receipt is lossless, private and idempotent" do
    invitation = nil
    assert_no_difference ["AiSpendEntry.count", "ProjectIntake.count", "InvitationDraftRevision.count"] do
      assert_difference "ClientRequestInvitation.count", 1 do
        invitation = deliver
      end
      assert_equal @row.id, invitation.invitation_draft_revision_id
      assert_equal @row.client_digest, invitation.approved_document_digest
      assert invitation.document_approved_at
      assert_operator @row.client_document.length, :>, 1200
      assert_equal @row.client_document, invitation.approved_document_for_recipient!(@recipient)
      refute_includes invitation.seed_goal, @draft.goal
      assert_nil invitation.approved_client_preview
      assert_raises(ActiveRecord::RecordNotFound) { invitation.approved_document_for_recipient!(@other) }
      assert_raises(ActiveRecord::RecordNotFound) { invitation.approved_document_for_recipient!(@owner) }
      assert_equal 1, DomainOutboxEvent.where(source_type: "ClientRequestInvitation",
        source_id: invitation.id, kind: "invitation_issued").count
      assert_no_difference ["ClientRequestInvitation.count", "DomainOutboxEvent.count", "ActivityEvent.count"] do
        assert_equal invitation.id, deliver.id
        assert_raises(InvitationDraftSession::Conflict) { deliver(recipient_id: @other.id) }
        assert_raises(InvitationDraftSession::Conflict) { deliver(project_type: "website") }
        assert_raises(InvitationDraftSession::Conflict) { deliver(client_digest: "b" * 64) }
        assert_raises(InvitationDraftSession::Conflict) { deliver(delivery_key: "b" * 32) }
      end
    end
    assert_raises(ActiveRecord::RecordInvalid) { invitation.update!(invitation_draft_revision: nil,
      approved_document_digest: nil, document_approved_at: nil) }
    invitation.reload
    invitation.update!(revoked_at: Time.current)
    assert_raises(ActiveRecord::RecordNotFound) { invitation.approved_document_for_recipient!(@recipient) }
  end

  test "consent, recipient verification, pause, ownership, pilot and stale source fail closed" do
    foreign = make_test_owner("binding-foreign@example.test")
    contact = WorkspaceContact.record!(workspace_id: @workspace.id, client_user_id: @recipient.id)
    assert_no_difference ["ClientRequestInvitation.count", "AiSpendEntry.count", "ProjectIntake.count"] do
      assert_raises(InvitationDraftSession::Invalid) { deliver(share_approved: false) }
      assert_raises(InvitationDraftSession::Invalid) { deliver(recipient_id: foreign.id) }
      # Client accounts cannot be persisted unverified by normal model validation.
      # Simulate a negative verification result at the locked lookup boundary,
      # without bypassing or changing production validation or DB constraints.
      relation = User.where(id: @recipient.id)
      @recipient.stub(:verified_client?, false) do
        relation.stub(:find_by, @recipient) do
          User.stub(:lock, relation) do
            assert_raises(InvitationDraftSession::Invalid) { deliver }
          end
        end
      end
      assert_raises(InvitationDraftSession::Invalid) { deliver(owner: foreign) }
      contact.update!(client_invites_paused_at: Time.current)
      assert_raises(InvitationDraftSession::Invalid) { deliver }
      contact.update!(client_invites_paused_at: nil)
      ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "false"
      assert_raises(InvitationDraftSession::Invalid) { deliver }
      ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] = "true"
      @draft.update!(goal: "Changed synthetic source after owner review")
      assert_raises(InvitationDraftSession::Conflict) { deliver }
    end
  end

  test "legacy key cannot alias canonical delivery and canonical source cannot be downgraded by reissue" do
    legacy = @workspace.client_request_invitations.create!(
      seed_title: "Legacy synthetic", seed_project_type: "rails_bugfix", seed_goal: "Legacy synthetic goal",
      recipient_user: @recipient, delivery_key: @arguments.fetch(:delivery_key),
      expires_at: 1.day.from_now, token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32)))
    assert_not legacy.document_bound?
    assert_no_difference "ClientRequestInvitation.count" do
      assert_raises(InvitationDraftSession::Conflict) { deliver }
    end
    invitation = deliver(delivery_key: "b" * 32)
    assert_no_difference "ClientRequestInvitation.count" do
      assert_raises(ActiveRecord::RecordInvalid) do
        @workspace.client_request_invitations.create!(
          seed_title: "Downgraded synthetic", seed_project_type: "rails_bugfix", seed_goal: "Synthetic reissue goal",
          reissued_from_invitation: invitation, recipient_user: @recipient, delivery_key: "d" * 32,
          expires_at: 1.day.from_now, token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32)))
      end
    end
  end

  test "outbox failure rolls back the invitation and newly recorded contact" do
    assert_no_difference ["ClientRequestInvitation.count", "WorkspaceContact.count", "DomainOutboxEvent.count"] do
      DomainOutboxEvent.stub(:enqueue_invitation_transition!, ->(*) { raise "synthetic rollback" }) do
        assert_raises(RuntimeError) { deliver }
      end
    end
  end

  test "signed review binds recipient email and exact document, requires consent and expires" do
    prepared = nil
    assert_no_difference ["ClientRequestInvitation.count", "WorkspaceContact.count", "AiSpendEntry.count", "ProjectIntake.count"] do
      prepared = InvitationDraft::DeliveryReview.prepare(owner: @owner, draft: @draft,
        recipient_email: @recipient.email, project_type: "rails_bugfix")
      assert_equal @row.client_document, prepared.fetch(:client_document)
      assert_equal @recipient.email, prepared.fetch(:recipient_email)
      assert_equal true, prepared.fetch(:approval_required)
      token = prepared.fetch(:review_token)
      assert_raises(InvitationDraftSession::Invalid) { reviewed_delivery(token, approved: false) }
      assert_raises(InvitationDraftSession::Invalid) { reviewed_delivery(token + "tampered") }
      @recipient.update!(email: "binding-changed@example.test")
      assert_raises(InvitationDraftSession::Conflict) { reviewed_delivery(token) }
      @recipient.update!(email: prepared.fetch(:recipient_email))
      travel 16.minutes do
        assert_raises(InvitationDraftSession::Invalid) { reviewed_delivery(token) }
      end
    end
    invitation = nil
    assert_difference "ClientRequestInvitation.count", 1 do
      invitation = reviewed_delivery(prepared.fetch(:review_token))
    end
    assert_equal @recipient.id, invitation.recipient_user_id
    assert_equal @row.id, invitation.invitation_draft_revision_id
    assert_no_difference "ClientRequestInvitation.count" do
      assert_equal invitation.id, reviewed_delivery(prepared.fetch(:review_token)).id
    end
  end

  test "delivery rejects changed approved profile and published catalogue" do
    @workspace.professional_profile.update!(onboarding_state: "draft")
    assert_no_difference "ClientRequestInvitation.count" do
      assert_raises(InvitationDraftSession::Conflict) { deliver }
    end
    @workspace.professional_profile.update!(onboarding_state: "approved")
    cap = @workspace.professional_profile.professional_capabilities.find_by!(domain: "rails")
    service = OwnerServices::Catalogue.new(workspace: @workspace)
    offering = service.create_draft!(service_fields(cap))
    version = offering.latest_version
    service.approve!(offering: offering, version: version.version, digest: version.digest, confirmed: true)
    service.publish!(offering: offering, version_id: version.id, digest: version.reload.digest, confirmed: true, owner: @owner)
    assert_no_difference "ClientRequestInvitation.count" do
      assert_raises(InvitationDraftSession::Conflict) { deliver }
    end
  end

  private

  def reviewed_delivery(token, approved: true)
    InvitationDraft::DeliveryReview.deliver!(owner: @owner, draft: @draft,
      review_token: token, share_approved: approved)
  end

  def deliver(**changes)
    InvitationDraft::AddressedDelivery.call(**@arguments.merge(changes))
  end
end
