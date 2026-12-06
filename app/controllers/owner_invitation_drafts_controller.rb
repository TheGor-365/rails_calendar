# Local commercial pilot only. JSON API for the forthcoming single-screen composer.
class OwnerInvitationDraftsController < ApplicationController
  before_action :require_draft_owner!
  before_action :load_draft, only: %i[show delivery_preview delivery_review task_plan_page task_context_review task_plan task_plan_result deliver update_selection selection_checkpoint save_selection_checkpoint discard_selection_checkpoint discover followup recover answer revisions document compose recover_composition preview private_notes save_private_note refine refinement_candidate apply_refinement discard_refinement authorize_ai revoke_ai]
  rescue_from InvitationDraftSession::Conflict, with: :conflict
  rescue_from InvitationDraftSession::Invalid, ActiveRecord::RecordInvalid, with: :invalid

  def composer
    @selection_catalog = InvitationDraft::Selection.new(owner: current_user, workspace: @workspace).catalog(locale: I18n.locale.to_s)
    render :composer, formats: [:html]
  rescue InvitationDraft::Context::Unavailable
    @selection_catalog = { categories: [], scopes: [], situations: [] }
    render :composer, formats: [:html]
  end

  def delivery_preview
    render json: InvitationDraft::DeliveryPreview.call(owner: current_user, draft: @draft)
  end

  def delivery_review
    if SignupRateWindow.blocked?(purpose: "addressed_invite_owner",
        identifier: current_user.id.to_s, seconds: 60, limit: 10)
      return head :too_many_requests
    end
    render json: InvitationDraft::DeliveryReview.prepare(owner: current_user, draft: @draft,
      recipient_email: params[:recipient_email], project_type: params[:project_type])
  end

  def task_plan_page
    render_task_plan_page
  end

  def task_context_review
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
    if SignupRateWindow.blocked?(purpose: "owner_ai_task_review",
        identifier: current_user.id.to_s, seconds: 60, limit: 10)
      return task_plan_error(:too_many_requests) if request.format.html?
      return head :too_many_requests
    end
    review = OwnerAi::TaskContextReview.prepare(owner: current_user, draft_id: @draft.id,
      operation: params[:operation], brief: params[:brief])
    if request.format.html?
      @review = review
      @brief = params[:brief].strip
      render_task_plan_page
    else
      render json: review
    end
  rescue InvitationDraftSession::Conflict
    request.format.html? ? task_plan_error(:conflict) : conflict
  rescue InvitationDraftSession::Invalid
    request.format.html? ? task_plan_error(:unprocessable_entity) : invalid
  end

  def task_plan
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
    html = request.format.html?
    entry = OwnerAi::Composer.new(workspace: @workspace).generate_for_task!(
      owner: current_user, draft: @draft, brief: params[:brief], review_token: params[:review_token],
      share_approved: html ? params[:share_approved] == "1" : params[:share_approved],
      paid_consent: html ? params[:paid_consent] == "1" : params[:paid_consent])
    if html
      redirect_to task_plan_result_owner_invitation_draft_path(@draft, entry_id: entry.id, format: :html), status: :see_other
    else
      render_task_plan(entry)
    end
  rescue OwnerAi::Composer::Unavailable
    request.format.html? ? task_plan_error(:service_unavailable) : head(:service_unavailable)
  rescue InvitationDraftSession::Conflict
    request.format.html? ? task_plan_error(:conflict) : conflict
  rescue InvitationDraftSession::Invalid
    request.format.html? ? task_plan_error(:unprocessable_entity) : invalid
  end

  def task_plan_result
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
    entry = @draft.ai_spend_entries.find_by(id: params[:entry_id],
      operation: OwnerAi::Composer::TASK_VERSION, status: "settled",
      professional_profile_id: @workspace.professional_profile&.id)
    return head :not_found unless entry
    render_task_plan(entry)
  end

  def deliver
    return invalid unless params[:share_approved] == true
    if SignupRateWindow.blocked?(purpose: "addressed_invite_owner",
        identifier: current_user.id.to_s, seconds: 60, limit: 10)
      return head :too_many_requests
    end
    invitation = InvitationDraft::DeliveryReview.deliver!(owner: current_user, draft: @draft,
      review_token: params[:review_token], share_approved: true)
    render json: { invitation_id: invitation.id, redirect_url: owner_invitation_path(invitation) }, status: :created
  end

  def history
    @draft_page = params[:page].to_s.match?(/\A[1-9][0-9]{0,5}\z/) ? params[:page].to_i : 1
    scope = @workspace.invitation_draft_sessions
    @draft_count = scope.count
    @drafts = scope.order(updated_at: :desc, id: :desc).offset((@draft_page - 1) * 50).limit(50)
    render :history, formats: [:html]
  end

  def index
    rows = @workspace.invitation_draft_sessions.order(updated_at: :desc, id: :desc).limit(50)
    render json: rows.map { |draft| {
      id: draft.id, title: draft.title, display_title: draft.display_title, state: draft.state,
      revision: draft.lock_version, updated_at: draft.updated_at, created_at: draft.created_at,
      updated_at_label: helpers.rc_local_datetime(draft.updated_at),
      created_at_label: helpers.rc_local_datetime(draft.created_at)
    } }
  end

  def create
    key = params[:creation_key]
    title = params[:title]
    goal = params[:goal]
    locale = params[:locale]
    return invalid unless key.is_a?(String) && key.match?(/\A[0-9a-f]{32}\z/) && locale.is_a?(String)
    if params.key?(:selection)
      return invalid unless params[:selection].is_a?(ActionController::Parameters)
      attributes = InvitationDraft::Selection.new(owner: current_user, workspace: @workspace)
        .attributes!(params[:selection].to_unsafe_h.to_h, locale: locale)
    else
      # Existing private JSON consumers remain compatible. The new UI uses selection only.
      return invalid unless title.is_a?(String) && goal.is_a?(String)
      attributes = { title: title.strip, goal: goal.strip, locale: locale, selection_seed: {} }
    end
    draft = @workspace.with_lock(requires_new: true) do
      existing = @workspace.invitation_draft_sessions.find_by(creation_key: key)
      if existing
        # V2 title is server-generated; an identical request saved before the
        # naming rule changed must still replay without rewriting the draft.
        comparable = if attributes.fetch(:selection_seed)["version"] == "selection_v2"
          attributes.except(:title)
        else
          attributes
        end
        raise InvitationDraftSession::Conflict unless comparable.all? { |name, value| existing.public_send(name) == value }
        existing
      else
        created = @workspace.invitation_draft_sessions.create!(attributes.merge(creation_key: key))
        Activity::Recorder.record_saved_task!(workspace: @workspace, draft: created, action: :created)
        created
      end
    end
    render json: draft.private_projection, status: :created
  rescue InvitationDraft::Context::Unavailable
    invalid
  end

  def update_selection
    return invalid unless params[:selection].is_a?(ActionController::Parameters) && params[:locale].is_a?(String)
    input = params[:selection].to_unsafe_h.to_h
    return invalid unless input.key?("items")
    attributes = InvitationDraft::Selection.new(owner: current_user, workspace: @workspace)
      .attributes!(input, locale: params[:locale])
    @draft.update_selection!(revision: params[:revision], attributes: attributes,
      checkpoint_version: params[:checkpoint_version]) do |saved|
      Activity::Recorder.record_saved_task!(workspace: @workspace, draft: saved, action: :selection_saved)
    end
    render json: @draft.reload.private_projection
  rescue InvitationDraft::Context::Unavailable
    invalid
  end

  def selection_checkpoint
    render json: { checkpoint: selection_recovery.read }
  end

  def save_selection_checkpoint
    return invalid unless params.key?(:checkpoint_version) && params[:selection].is_a?(ActionController::Parameters) &&
      params[:locale].is_a?(String) && (params[:checkpoint_version].nil? || valid_checkpoint_version?)
    row = selection_recovery.save!(base_revision: params[:base_revision], expected_version: params[:checkpoint_version],
      input: params[:selection].to_unsafe_h.to_h, locale: params[:locale])
    render json: { checkpoint: row }
  end

  def discard_selection_checkpoint
    return invalid unless valid_checkpoint_version?
    selection_recovery.discard!(expected_version: params[:checkpoint_version])
    head :no_content
  end

  def authorize_ai
    InvitationDraft::SessionBudget.authorize!(@draft, revision: params[:revision], cents: params[:limit_cents], consent: params[:paid_consent])
    render json: @draft.reload.private_projection
  end

  def revoke_ai
    InvitationDraft::SessionBudget.revoke!(@draft, revision: params[:revision])
    render json: @draft.reload.private_projection
  end

  def show
    if params[:ai_context] == "1"
      response.headers["X-Robots-Tag"] = "noindex, nofollow"
      return render json: OwnerAi::TaskContext.read(owner: current_user, draft_id: @draft.id)
    end
    render json: @draft.private_projection
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  def revisions
    rows = @draft.invitation_draft_revisions.order(number: :desc).limit(100)
    render json: { revisions: rows.map(&:metadata),
      current_source_digest: InvitationDraft::RevisionWriter.source_digest(@draft) }
  end

  def document
    return head :not_found unless %w[client owner].include?(params[:audience])
    number = params[:number].to_s
    return head :not_found unless number.match?(/\A[1-9][0-9]{0,8}\z/)
    row = @draft.invitation_draft_revisions.find_by(number: number.to_i)
    return head :not_found unless row
    body = row.document_for(params[:audience])
    response.headers["X-Content-Type-Options"] = "nosniff"
    send_data body, filename: "invitation-v#{row.number}-#{params[:audience]}.md",
      type: "text/plain; charset=utf-8", disposition: "attachment"
    response.headers["Cache-Control"] = "no-store"
  rescue InvitationDraftRevision::IntegrityError
    head :conflict
  end

  def compose
    return invalid unless InvitationDraft::SessionBudget.authorized?(@draft, params[:paid_consent])
    row = InvitationDraft::Composition.new(owner: current_user, draft: @draft).generate!(
      revision: params[:revision], paid_consent: params[:paid_consent])
    render_composition(row)
  rescue InvitationDraft::Composition::Unavailable
    render json: { draft: @draft.reload.private_projection, error: "composition_unavailable" }, status: :service_unavailable
  end

  def recover_composition
    row = InvitationDraft::Composition.new(owner: current_user, draft: @draft).recover!
    render_composition(row)
  rescue InvitationDraft::Composition::Unavailable
    head :service_unavailable
  end

  def preview
    number = params[:number].to_s
    return head :not_found unless number.match?(/\A[1-9][0-9]{0,8}\z/)
    row = @draft.invitation_draft_revisions.find_by(number: number.to_i)
    return head :not_found unless row
    documents = { "client" => row.document_for("client"), "owner" => row.document_for("owner") }
    package = InvitationDraft::Protocol::Package.new(row.package, allowed_evidence_ids: row.allowed_evidence_ids)
    raise InvitationDraftRevision::IntegrityError unless package.digest == row.package_digest &&
      package.documents(locale: row.locale) == documents
    render json: { revision: row.metadata, blocks: row.package.fetch("blocks").map { |block| block.slice("id", "section", "human", "technical") },
      documents: documents, presentation: package.presentation(locale: row.locale),
      delivery_defaults: InvitationDraft::DeliveryDefaults.call(draft: @draft, row: row) }
  rescue InvitationDraftRevision::IntegrityError, ArgumentError, KeyError, TypeError
    head :conflict
  end

  def private_notes
    number = params[:number].to_s
    return head :not_found unless number.match?(/\A[1-9][0-9]{0,8}\z/)
    render json: InvitationDraft::PrivateNotes.new(owner: current_user, draft: @draft).read(number: number.to_i)
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  def save_private_note
    number = params[:number].to_s
    return head :not_found unless number.match?(/\A[1-9][0-9]{0,8}\z/)
    render json: InvitationDraft::PrivateNotes.new(owner: current_user, draft: @draft).save!(
      number: number.to_i, package_digest: params[:package_digest], requirement_id: params[:requirement_id],
      base_version: params[:base_version], note: params[:private_note])
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  def refine
    return invalid unless InvitationDraft::SessionBudget.authorized?(@draft, params[:paid_consent])
    candidate = refinement.generate!(revision: params[:revision], base_number: params[:base_number],
      base_digest: params[:base_digest], block_ids: params[:block_ids],
      instruction: params[:instruction], paid_consent: params[:paid_consent])
    render_refinement(candidate)
  rescue InvitationDraft::Refinement::Unavailable
    render json: { draft: @draft.reload.private_projection, error: "refinement_unavailable" }, status: :service_unavailable
  end

  def refinement_candidate
    render_refinement(refinement.candidate!)
  rescue InvitationDraft::Refinement::Unavailable
    head :service_unavailable
  end

  def apply_refinement
    row = refinement.apply!(revision: params[:revision], candidate_digest: params[:candidate_digest])
    render_composition(row)
  rescue InvitationDraft::Refinement::Unavailable
    head :service_unavailable
  end

  def discard_refinement
    refinement.discard!(revision: params[:revision])
    render_refinement(nil, status: :ok)
  rescue InvitationDraft::Refinement::Unavailable
    head :service_unavailable
  end

  def discover
    run_discovery(followup: false)
  end

  def followup
    run_discovery(followup: true)
  end

  def recover
    @draft.recover_discovery!
    render json: @draft.private_projection
  end

  def answer
    data = params[:answer]
    return invalid unless data.is_a?(ActionController::Parameters)
    @draft.save_answer!(question_id: params[:question_id], answer: data.to_unsafe_h,
      revision: params[:revision])
    render json: @draft.private_projection
  end

  private

  def render_task_plan(entry)
    context = OwnerAi::TaskContext.read(owner: current_user, draft_id: @draft.id)
    profile = OwnerAi::ApprovedProfileContext.new(workspace: @workspace)
    result = entry.result
    current = profile.snapshot.present? &&
      result["task_context_revision"] == context.fetch("context_revision") &&
      result["profile_version"] == profile.snapshot.version &&
      result["task_profile_digest"] == profile.snapshot.digest
    projection = { entry_id: entry.id, current: !!current, status: entry.status,
      result: result.slice(*OwnerAi::Composer::SCHEMA.fetch(:required)) }
    if request.format.html?
      @plan_result = projection
      render_task_plan_page
    else
      render json: projection
    end
  end

  def render_task_plan_page(status: :ok)
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
    @draft.reload
    profile = OwnerAi::ApprovedProfileContext.new(workspace: @workspace)
    @plan_entries = @draft.ai_spend_entries.where(operation: OwnerAi::Composer::TASK_VERSION,
      professional_profile_id: profile.profile&.id).order(id: :desc).limit(10)
    @plan_budget = InvitationDraft::SessionBudget.summary(@draft)
    @plan_ready = OwnerIntelligence::Grok.enabled? && profile.snapshot.present? &&
      @plan_budget.fetch(:authorized) && @plan_budget.fetch(:remaining_ticks) >= AiSpendLedger::PER_CALL_RESERVE_TICKS &&
      !@draft.ai_operation_pending? &&
      !@draft.ai_spend_entries.where(operation: OwnerAi::Composer::TASK_VERSION, status: %w[reserved uncertain]).exists?
    render :task_plan_page, formats: [:html], status: status
  end

  def task_plan_error(status)
    @brief = params[:brief].is_a?(String) ? params[:brief].slice(0, 1200) : ""
    @review = nil
    @plan_error = status
    render_task_plan_page(status: status)
  end

  def valid_checkpoint_version?
    params[:checkpoint_version].is_a?(String) && params[:checkpoint_version].match?(/\A[0-9a-f]{32}\z/)
  end

  def selection_recovery
    InvitationDraft::SelectionRecovery.new(owner: current_user, draft: @draft)
  end

  def refinement
    InvitationDraft::Refinement.new(owner: current_user, draft: @draft)
  end

  def render_refinement(candidate, status: nil)
    render json: { draft: @draft.reload.private_projection, candidate: candidate },
      status: status || (candidate ? :ok : :accepted)
  end

  def render_composition(row)
    render json: { draft: @draft.reload.private_projection, document_revision: row&.metadata },
      status: row ? :ok : :accepted
  end

  def run_discovery(followup:)
    return invalid unless InvitationDraft::SessionBudget.authorized?(@draft, params[:paid_consent])
    started = @draft.begin_discovery!(revision: params[:revision], followup: followup)
    return render(json: @draft.private_projection) unless started

    begin
      entry = InvitationDraft::Discovery.new(owner: current_user, workspace: @workspace).generate!(
        title: @draft.title, goal: @draft.goal, locale: @draft.locale, paid_consent: params[:paid_consent], draft: @draft,
        answered_questions: followup ? @draft.questions.map { |card| card.merge("answer" => @draft.answers.fetch(card.fetch("id"))) } : [],
        before_reserve: ->(digest) { @draft.bind_discovery!(digest) }
      )
      @draft.complete_discovery!(entry)
    rescue InvitationDraft::Discovery::BudgetBlocked
      @draft.block_discovery_for_budget!
      return render json: @draft.private_projection.merge(error: "ai_budget_exhausted"), status: :unprocessable_entity
    rescue InvitationDraft::Discovery::Unavailable, InvitationDraftSession::Invalid,
           ArgumentError, KeyError, TypeError, ActiveRecord::RecordInvalid
      @draft.fail_discovery!
      return render json: @draft.private_projection, status: :service_unavailable
    end
    render json: @draft.private_projection
  end

  def require_draft_owner!
    response.headers["Cache-Control"] = "no-store"
    return head :not_found unless ClientRequestPilot.enabled?(request: request)
    return head :unauthorized unless owner_signed_in?
    @workspace = current_user.owner_workspace
    head :not_found unless @workspace
  end

  def load_draft
    @draft = @workspace.invitation_draft_sessions.find_by(id: params[:id])
    head :not_found unless @draft
  end

  def conflict
    render json: { error: "stale_or_conflicting_revision" }, status: :conflict
  end

  def invalid
    render json: { error: "invalid_draft_input" }, status: :unprocessable_entity
  end
end
