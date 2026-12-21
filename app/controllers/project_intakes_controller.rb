class ProjectIntakesController < ApplicationController
  before_action :require_intake_demo!, only: %i[new create]
  before_action :set_intake, only: %i[show reply acknowledge]
  before_action :require_intake_access!, only: %i[show reply acknowledge]

  def new
    return redirect_to owner_invitation_composer_path if owner_invitation_entry?

    @intake = ProjectIntake.new
  end

  def create
    return redirect_to owner_invitation_composer_path, status: :see_other if owner_invitation_entry?

    @intake = ProjectIntake.new(intake_params)
    if params[:demo_consent] == "1"
      @intake.demo_consent_at = Time.current
    else
      @intake.errors.add(:base, I18n.t("intake.flash_consent"))
    end

    if @intake.errors.empty? && @intake.save
      session[:project_intake_id] = @intake.id
      @intake.intake_messages.create!(
        role: "assistant",
        body: I18n.t("intake.flash_intro")
      )
      redirect_to project_intake_path(@intake), notice: I18n.t("intake.flash_created")
    else
      render :new, status: :unprocessable_entity
    end
  end

  def show
    prepare_show
    # A legacy administrator can view the demo but must not consume an
    # actual DB owner's read receipt. Only displayed client turns count.
    if owner_signed_in?
      # The latest client-authored turn is fully visible in the current-context
      # panel. Never advance the read cursor to a hidden or undisplayed turn.
      OwnerIntakeInbox.mark_seen!(owner: current_user, intake: @intake,
                                  displayed_messages: [@latest_client_message].compact)
    end
  end

  def reply
    # The legacy offline quiz accepts a synthetic participant's answer, not a
    # provider-authored reply. Do not impersonate a real verified client.
    return head :forbidden if @intake.client_user_id.present?

    unless @intake.status == "interviewing" && @intake.client_message_count < ProjectIntake::MAX_CLIENT_MESSAGES
      return redirect_to project_intake_path(@intake), alert: I18n.t("intake.flash_interview_limit")
    end

    message = @intake.intake_messages.new(role: "client", body: params[:answer].to_s.strip)
    unless message.save
      @message_errors = message.errors.full_messages
      prepare_show
      return render :show, status: :unprocessable_entity
    end

    # At the eighth answer, finish the interview. Do not ask a ninth
    # question or spend on a Grok request the user cannot answer.
    if @intake.client_message_count >= ProjectIntake::MAX_CLIENT_MESSAGES
      @intake.intake_messages.create!(
        role: "assistant",
        body: "Interview complete. An administrator can now generate and review the proposed specification."
      )
      return redirect_to project_intake_path(@intake), notice: I18n.t("intake.flash_interview_done")
    end

    # All API calls require explicitly configured server-side credentials.
    # Public demo is disabled by default; global AI daily quota is database-backed.
    answer, source = Intake::Grok.new(@intake).interview_question
    @intake.intake_messages.create!(role: "assistant", body: answer)
    redirect_to project_intake_path(@intake),
                notice: I18n.t(source == "grok" ? "intake.flash_generated_ai" : "intake.flash_generated_template")
  end

  def acknowledge
    spec = @intake.published_spec
    return head :conflict unless spec&.approved?

    spec.update!(client_reviewed_at: Time.current) if spec.client_reviewed_at.nil?
    # A client reviewing the previous published version must not discard the
    # pending newer draft/version review state.
    @intake.update!(status: "client_reviewed") if @intake.status == "owner_approved"
    redirect_to project_intake_path(@intake), notice: I18n.t("intake.flash_review_recorded")
  end

  private

  # Commercial owner creation uses the invitation composer, not the legacy standalone form.
  def owner_invitation_entry?
    owner_signed_in? && ClientRequestPilot.enabled?(request: request)
  end

  def intake_params
    params.require(:project_intake).permit(:title, :project_type, :goal)
  end

  def set_intake
    @intake = ProjectIntake.find(params[:id])
  end

  def require_intake_demo!
    return if admin_signed_in? || ENV["RC_INTAKE_PUBLIC_DEMO"] == "true"

    redirect_to admin_login_path, alert: "Intake is restricted to a synthetic demonstration"
  end

  def require_intake_access!
    return head :not_found unless ProjectIntake.submitted_for_owner.exists?(id: @intake.id)

    if owner_signed_in?
      return if @intake.workspace_id.present? &&
                @intake.workspace_id == current_user.owner_workspace&.id
      return if @intake.workspace_id.nil? && User.where(role: "owner").count == 1
      return head :not_found
    end
    return if admin_signed_in?
    return if ENV["RC_INTAKE_PUBLIC_DEMO"] == "true" && session[:project_intake_id] == @intake.id

    head :not_found
  end

  def prepare_show
    if owner_signed_in? && @intake.client_request_invitation&.document_bound?
      response.headers["Cache-Control"] = "private, no-store"
      response.headers["X-Robots-Tag"] = "noindex, nofollow"
      begin
        @submitted_context = Intake::ContextualDiscovery.submitted_for_owner(intake: @intake, owner: current_user)
      rescue Intake::ContextualDiscovery::Invalid, InvitationDraftRevision::IntegrityError, ActiveRecord::RecordNotFound
        @contextual_receipt_unavailable = true
      end
    end
    @message_total = @intake.intake_messages.count
    @messages = @intake.intake_messages.order(id: :desc).limit(20).reverse
    @latest_client_message = @intake.intake_messages.where(role: "client").order(id: :desc).first
    @latest_spec = admin_signed_in? ? @intake.latest_spec : @intake.published_spec
    @milestones = @intake.project_milestones.order(:position).to_a
    @visible_month = begin
      value = params[:start_date].present? ? Date.iso8601(params[:start_date].to_s) : (@milestones.first&.start_on || Date.current)
      value.year.between?(2000, 2100) ? value : Date.current
    rescue Date::Error
      @milestones.first&.start_on || Date.current
    end
  end
end
