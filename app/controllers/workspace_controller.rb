# Private owner dashboard; future clients require a separate tenant-scoped implementation.
class WorkspaceController < ApplicationController
  before_action :require_owner_access!

  def home
    workspace = current_user.owner_workspace
    if workspace && ClientRequestPilot.enabled?(request: request)
      response.headers["Cache-Control"] = "private, no-store"
      response.headers["X-Robots-Tag"] = "noindex, nofollow"
      # Capture the marker before reading the regions, so a racing commit
      # cannot label old rendered records with a newer revision.
      @saved_task_revision = Activity::SavedTaskRevision.for(workspace: workspace)
    end
    @upcoming = Consultation.where("end_time > ?", Time.current).order(:start_time, :id).limit(5)
    @upcoming_count = Consultation.where("end_time > ?", Time.current).count
    owned = ProjectIntake.submitted_for_owner.where(workspace_id: current_user.owner_workspace&.id)
    owned = owned.or(ProjectIntake.submitted_for_owner.where(workspace_id: nil)) if User.where(role: "owner").count == 1
    @intake_count = owned.count
    @review_count = owned.where(status: "draft_spec").count
    @recent_intakes = owned.order(created_at: :desc, id: :desc).limit(5)
    @practice_profile = workspace&.professional_profile
    if @saved_task_revision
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
