# Read the same relationship from each participant's own scope.
class WorkspaceContactsController < ApplicationController
  before_action :require_access!
  before_action :private_headers!

  def index
    @contacts = contacts.includes(:client_user, :workspace).order(id: :desc).limit(100)
  end

  def show
    @contact = contacts.find_by(id: params[:id])
    return head :not_found unless @contact

    scope = @contact.workspace.client_request_invitations
    @invitations = scope.where(recipient_user_id: @contact.client_user_id)
      .or(scope.where(claimed_by_user_id: @contact.client_user_id))
      .order(created_at: :desc, id: :desc).limit(50)
    @requests = ProjectIntake.where(workspace_id: @contact.workspace_id,
      client_user_id: @contact.client_user_id).includes(:client_request_invitation)
      .order(created_at: :desc, id: :desc).limit(50)
    if owner_signed_in?
      @requests = @requests.left_joins(:client_request_invitation)
        .where("client_request_invitations.id IS NULL OR client_request_invitations.submitted_at IS NOT NULL")
    end
  end

  # Each participant may change only their own pause. Serialize with issuance.
  def update
    contact = contacts.find_by(id: params[:id])
    return head :not_found unless contact
    action = params[:invitation_preference]
    return head :unprocessable_entity unless %w[pause resume].include?(action)

    contact.workspace.with_lock do
      contact.reload
      attribute = owner_signed_in? ? :owner_invites_paused_at : :client_invites_paused_at
      contact.update!(attribute => (action == "pause" ? contact.public_send(attribute) || Time.current : nil))
    end
    redirect_to workspace_contact_path(contact), status: :see_other
  end

  private

  def contacts
    if owner_signed_in?
      WorkspaceContact.where(workspace_id: current_user.owner_workspace&.id)
    else
      current_user.workspace_contacts
    end
  end

  def require_access!
    return head :not_found unless ClientRequestPilot.enabled?(request: request)
    return head :not_found unless owner_signed_in? || client_signed_in?
  end

  def private_headers!
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
  end
end
