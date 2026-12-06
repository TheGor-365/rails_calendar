# Private R1B command transport; no legacy global counts, AI or public sharing.
class OwnerSetupController < ApplicationController
  before_action :private_response!
  before_action :require_owner!
  before_action :require_scoped_production_mode!
  rescue_from ActiveRecord::RecordNotFound, with: :not_found
  rescue_from OwnerIntelligence::ManualProfile::Invalid, ActionController::ParameterMissing,
    ActiveRecord::RecordInvalid, with: :invalid
  rescue_from OwnerIntelligence::ManualProfile::Stale, with: :stale

  def show
    return render_interview if request.format.html?
    render json: projection(service.profile)
  end

  def start
    profile = service.start!
    if request.format.html?
      flash[:wa_dialog_outcome] = "replace"
      return redirect_to owner_setup_path(format: :html), status: :see_other
    end
    render json: projection(profile)
  end

  def update
    input = params.require(:owner_answer)
    raise OwnerIntelligence::ManualProfile::Invalid unless input.is_a?(ActionController::Parameters)
    revision = input[:base_revision]
    unless (revision.is_a?(Integer) && revision.between?(0, 999_999_999)) ||
           (revision.is_a?(String) && revision.match?(/\A\d{1,9}\z/))
      raise OwnerIntelligence::ManualProfile::Invalid
    end
    choices = input.fetch(:selected_options, [])
    unsure = input[:unsure]
    unless [true, false, "1", "0"].include?(unsure)
      raise OwnerIntelligence::ManualProfile::Invalid
    end
    answer = service.save_answer!(section_key: params[:section_key], selected_options: choices,
      notes: input.fetch(:notes, ""), unsure: unsure == true || unsure == "1", base_revision: revision.to_i)
    if request.format.html?
      keys = OwnerIntelligence::Catalog::KEYS
      flash[:wa_dialog_outcome] = "replace"
      return redirect_to owner_setup_path(format: :html, step: keys[keys.index(answer.section_key) + 1] || answer.section_key), status: :see_other
    end
    render json: { answer: answer.snapshot, profile: projection(service.profile) }
  end

  def review_page
    return head :not_found unless request.format.html?
    prepare_review
    if @profile.onboarding_state == "approved" && @profile.approved_snapshot && params[:edit] != "1"
      @approved = @profile.approved_snapshot
      @payload = @approved.payload
    end
    render :profile_review
  end

  def review
    proposal = service.preview(**profile_text)
    if request.format.html?
      if params[:edit_preview] == "1"
        prepare_review
        payload = proposal.fetch(:payload)
        @text = { headline: payload.fetch("headline"), private_summary: payload.fetch("private_summary"), public_summary: payload.fetch("public_summary_draft") }
        @provisional_edit = true
        return render :profile_review
      end
      @payload = proposal.fetch(:payload)
      @review_token = proposal.fetch(:review_token)
      return render :profile_review
    end
    render json: proposal
  end

  def approve
    snapshot = service.approve!(**profile_text, review_token: params[:review_token],
      confirmed: params[:confirmation] == true || params[:confirmation] == "1")
    if request.format.html?
      flash[:wa_dialog_outcome] = "replace"
      return redirect_to owner_setup_review_page_path, status: :see_other
    end
    render json: { version: snapshot.version, profile: projection(service.profile) }
  end

  private

  def prepare_review
    @profile = service.profile || raise(ActiveRecord::RecordNotFound)
    raise OwnerIntelligence::ManualProfile::Invalid unless @profile.interview_complete?
    @answers = @profile.owner_interview_answers.index_by(&:section_key)
    @text = { headline: @profile.headline.to_s, private_summary: @profile.private_summary.to_s, public_summary: @profile.public_summary.to_s }
  end

  def render_review_error(status, error)
    @profile = service.profile
    return head :not_found unless @profile
    unless @profile.interview_complete?
      return redirect_to owner_setup_path(format: :html), status: :see_other
    end
    prepare_review
    input = params[:professional_profile]
    if input.is_a?(ActionController::Parameters)
      { headline: 160, private_summary: 1500, public_summary: 1000 }.each do |key, limit|
        @text[key] = input[key].first(limit) if input[key].is_a?(String)
      end
    end
    @review_error = error
    render :profile_review, status: status
  end

  def render_interview(status: :ok, error: nil)
    @profile = service.profile
    @keys = OwnerIntelligence::Catalog::KEYS
    @answers = @profile ? @profile.owner_interview_answers.index_by(&:section_key) : {}
    requested = params[:section_key] || params[:step]
    @current_key = @keys.include?(requested) ? requested : (@keys.find { |key| !@answers.key?(key) } || @keys.last)
    @answer = @answers[@current_key]
    @choices = @answer&.selected_options || []
    @notes = @answer&.notes.to_s
    @unsure = @answer&.unsure || false
    @revision = @answer&.revision || 0
    @error = error
    if error && params[:owner_answer].is_a?(ActionController::Parameters)
      submitted = params[:owner_answer]
      @choices = Array(submitted[:selected_options]) & OwnerIntelligence::Catalog.options_for(@current_key).keys
      @notes = submitted[:notes].is_a?(String) ? submitted[:notes].first(800) : ""
      @unsure = [true, "1"].include?(submitted[:unsure])
      @revision = submitted[:base_revision].to_s.match?(/\A\d{1,9}\z/) ? submitted[:base_revision].to_i : @revision
    end
    render :interview, status: status
  end

  def private_response!
    response.headers["Cache-Control"] = "no-store, private"
  end

  def require_owner!
    head :unauthorized unless owner_signed_in?
  end

  def require_scoped_production_mode!
    head :not_found if Rails.env.production? && !r1b_scoped_owner_mode?
  end

  def service
    @service ||= OwnerIntelligence::ManualProfile.new(owner: current_user)
  end

  def projection(profile)
    return { state: "not_started", completed: 0, total: OwnerIntelligence::Catalog::KEYS.length, answers: [] } unless profile
    {
      state: profile.onboarding_state,
      completed: profile.completed_sections,
      total: OwnerIntelligence::Catalog::KEYS.length,
      answers: profile.owner_interview_answers.order(:section_key).map(&:snapshot),
      approved_version: profile.approved_snapshot&.version,
      headline: profile.headline,
      private_summary: profile.private_summary,
      public_summary: profile.public_summary
    }
  end

  def profile_text
    input = params.require(:professional_profile)
    raise OwnerIntelligence::ManualProfile::Invalid unless input.is_a?(ActionController::Parameters)
    { headline: input[:headline], private_summary: input[:private_summary], public_summary: input[:public_summary] }
  end

  def not_found
    render json: { error: "not_found" }, status: :not_found
  end

  def stale
    return render_interview(status: :conflict, error: "stale") if request.format.html? && action_name == "update"
    return render_review_error(:conflict, "stale") if request.format.html? && %w[review approve review_page].include?(action_name)
    render json: { error: "stale" }, status: :conflict
  end

  def invalid
    return render_interview(status: :unprocessable_entity, error: "invalid") if request.format.html? && action_name == "update"
    return render_review_error(:unprocessable_entity, "invalid") if request.format.html? && %w[review approve review_page].include?(action_name)
    render json: { error: "invalid" }, status: :unprocessable_entity
  end
end
