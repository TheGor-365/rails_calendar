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
    render json: projection(service.profile)
  end

  def start
    render json: projection(service.start!)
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
    render json: { answer: answer.snapshot, profile: projection(service.profile) }
  end

  def review
    render json: service.preview(**profile_text)
  end

  def approve
    snapshot = service.approve!(**profile_text, review_token: params[:review_token],
      confirmed: params[:confirmation] == true || params[:confirmation] == "1")
    render json: { version: snapshot.version, profile: projection(service.profile) }
  end

  private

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
    render json: { error: "stale" }, status: :conflict
  end

  def invalid
    render json: { error: "invalid" }, status: :unprocessable_entity
  end
end
