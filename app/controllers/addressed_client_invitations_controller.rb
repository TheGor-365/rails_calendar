# Recipient-only inbox. No bearer token or owner artifact access.
class AddressedClientInvitationsController < ApplicationController
  before_action :require_access!
  before_action :load_invitation!, except: :index
  after_action :private_headers!

  def index
    @invitations = ClientRequestInvitation.addressed_to(current_user).order(created_at: :desc, id: :desc).limit(50)
    @requests = current_user.client_project_intakes.includes(:client_request_invitation).order(created_at: :desc, id: :desc).limit(50)
  end

  def show
    @state = @invitation.state
    unless %i[expired revoked].include?(@state)
      if @invitation.document_bound?
        @approved_document = @invitation.approved_document_for_recipient!(current_user)
        row = @invitation.invitation_draft_revision
        package = InvitationDraft::Protocol::Package.new(row.package, allowed_evidence_ids: row.allowed_evidence_ids)
        unless package.digest == row.package_digest && package.documents(locale: row.locale).fetch("client") == @approved_document
          raise InvitationDraftRevision::IntegrityError, "Client presentation mismatch"
        end
        @approved_presentation = package.presentation(locale: row.locale)
        @approved_document_number = row.number
      end
    end
    render "client_invitations/show", status: (%i[expired revoked].include?(@state) ? :gone : :ok)
  rescue InvitationDraftRevision::IntegrityError, ArgumentError, KeyError, TypeError
    @state = :invalid
    @approved_document = nil
    @approved_presentation = nil
    render "client_invitations/show", status: :conflict
  end

  def read
    @invitation.with_lock do
      @invitation.update!(recipient_read_at: Time.current) if @invitation.recipient_read_at.nil?
    end
    redirect_to addressed_client_invitation_path(@invitation), status: :see_other
  end

  def claim
    result = OwnerInvitations::Claim.call(invitation: @invitation, client: current_user)
    if result.is_a?(ProjectIntake)
      @invitation.with_lock do
        @invitation.update!(recipient_read_at: Time.current) if @invitation.recipient_read_at.nil?
      end
      redirect_to (@invitation.reload.submitted_at.present? ? client_request_path(result) : edit_client_request_path(result)), status: :see_other
    else
      @state = result
      render "client_invitations/show", status: :conflict
    end
  end

  private

  def require_access!
    return head :not_found unless ClientRequestPilot.enabled?(request: request)
    redirect_to sign_in_path unless client_signed_in?
  end

  def load_invitation!
    @invitation = ClientRequestInvitation.addressed_to(current_user).find_by(id: params[:id])
    head :not_found unless @invitation
  end

  def private_headers!
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
  end
end
