# Private owner dashboard; future clients require a separate tenant-scoped implementation.
class WorkspaceController < ApplicationController
  before_action :require_owner_access!

  def home
    @upcoming = Consultation.where("end_time > ?", Time.current).order(:start_time, :id).limit(5)
    @upcoming_count = Consultation.where("end_time > ?", Time.current).count
    owned = ProjectIntake.submitted_for_owner.where(workspace_id: current_user.owner_workspace&.id)
    owned = owned.or(ProjectIntake.submitted_for_owner.where(workspace_id: nil)) if User.where(role: "owner").count == 1
    @intake_count = owned.count
    @review_count = owned.where(status: "draft_spec").count
    @recent_intakes = owned.order(created_at: :desc, id: :desc).limit(5)
    workspace = current_user.owner_workspace
    @practice_profile = workspace&.professional_profile
    if workspace && ClientRequestPilot.enabled?(request: request)
      response.headers["Cache-Control"] = "no-store"
      @invitation_draft_count = workspace.invitation_draft_sessions.count
      @invitation_drafts = workspace.invitation_draft_sessions.order(updated_at: :desc, id: :desc).limit(5)
    end
    invitations = workspace ? workspace.client_request_invitations : ClientRequestInvitation.none
    @outgoing_invitations = invitations
      .includes(:project_intake).order(created_at: :desc, id: :desc).limit(8)
    @outgoing_count = invitations.count
  end

  private

  def require_owner_access!
    return if owner_signed_in?
    # Legacy admin cookies cannot authorize these unscoped owner reports.
    redirect_to sign_in_path, alert: "Owner sign-in required"
  end
end
