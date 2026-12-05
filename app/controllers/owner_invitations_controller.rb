# Owner-only fictional E2 invitation pilot. Never enabled for real customers.
class OwnerInvitationsController < ApplicationController
  before_action :require_pilot!
  before_action :require_owner!

  def index
    load_index
    if params.key?(:contact_id)
      contact = @workspace.workspace_contacts.find_by(id: params[:contact_id])
      return head :not_found unless contact && contact.client_user.verified_client?
      @recipient_contact = contact
      @recipient_email = contact.client_user.email
    end
    # Reuse only this owner's saved fictional brief; never revive its bearer token.
    source_id = params[:from_invitation_id].to_s
    if source_id.match?(/\A[1-9]\d*\z/)
      source = @workspace.client_request_invitations.find_by(id: source_id)
      return head :not_found unless source
      if source.document_bound?
        return redirect_to owner_invitation_composer_path(draft_id: source.invitation_draft_revision.invitation_draft_session_id)
      end

      @reused_ai_entry = source.owner_ai_entry if source.owner_ai_entry&.status == "settled" &&
        source.owner_ai_entry.result.is_a?(Hash) &&
        OwnerAi::PageActionRegistry.allowed?(:invitation, source.owner_ai_entry.result["purpose"])
      @invitation = @workspace.client_request_invitations.new(
        seed_title: source.seed_title,
        seed_project_type: source.seed_project_type,
        seed_goal: source.seed_goal,
        brief_selections: source.brief_selections,
        brief_decisions: source.brief_decisions,
        brief_notes: source.brief_notes,
        owner_ai_entry_id: source.owner_ai_entry_id,
        approved_client_preview: source.approved_client_preview,
        service_version_ids: source.valid_published_versions? ? source.service_version_ids : [],
        reissued_from_invitation: source
      )
    elsif params.key?(:from_invitation_id)
      return head :not_found
    end
  end

  def create
    load_index
    raw_ids = Array(params[:service_version_ids]).reject(&:blank?)
    ids_valid = raw_ids.length <= 6 && raw_ids.uniq.length == raw_ids.length &&
      raw_ids.all? { |id| id.to_s.match?(/\A[1-9]\d*\z/) }
    @invitation = @workspace.client_request_invitations.new(proposal_params)
    source_id = params[:proposal].is_a?(ActionController::Parameters) ?
      params[:proposal][:reissued_from_invitation_id].to_s : ""
    if source_id.present?
      return head :not_found unless source_id.match?(/\A[1-9]\d*\z/)
      source = @workspace.client_request_invitations.find_by(id: source_id)
      return head :not_found unless source
      @invitation.reissued_from_invitation = source
    end
    raw_proposal = params[:proposal]
    raw_selections = raw_proposal.is_a?(ActionController::Parameters) ? raw_proposal[:brief_selections] : nil
    raw_decisions = raw_proposal.is_a?(ActionController::Parameters) ? raw_proposal[:brief_decisions] : nil
    selections = raw_selections.respond_to?(:to_unsafe_h) ? raw_selections.to_unsafe_h : raw_selections
    decisions = raw_decisions.respond_to?(:to_unsafe_h) ? raw_decisions.to_unsafe_h : raw_decisions
    selections ||= {}
    decisions ||= {}
    @invitation.brief_selections = InvitationBriefTaxonomy.valid?(selections) ? selections : { "invalid" => ["invalid"] }
    @invitation.brief_decisions = InvitationBriefTaxonomy.valid_decisions?(decisions) ? decisions : { "invalid" => "invalid" }
    @invitation.brief_notes = raw_proposal[:brief_notes].to_s.strip.slice(0, 351) if raw_proposal.is_a?(ActionController::Parameters)
    @invitation.service_version_ids = ids_valid ? raw_ids.map(&:to_i) : [-1]
    @invitation.owner_ai_entry_id = raw_proposal[:owner_ai_entry_id].presence if raw_proposal.is_a?(ActionController::Parameters)
    @invitation.approved_client_preview = raw_proposal[:approved_client_preview].to_s.strip.presence if
      raw_proposal.is_a?(ActionController::Parameters) && raw_proposal[:share_preview] == "1"
    contact_id = params[:recipient_contact_id]
    if contact_id.present?
      return addressed_error unless contact_id.is_a?(String) && contact_id.match?(/\A[1-9]\d*\z/)
      @recipient_contact = @workspace.workspace_contacts.includes(:client_user).find_by(id: contact_id)
      return addressed_error unless @recipient_contact&.client_user&.verified_client?
      @recipient_email = @recipient_contact.client_user.email
      return issue_addressed(@recipient_email, recipient: @recipient_contact.client_user)
    end
    email = params[:recipient_email]
    return head :unprocessable_entity if email.present? && !email.is_a?(String)
    return issue_addressed(email.strip.downcase) if email.to_s.strip.present?
    @invitation.expires_at = ClientRequestInvitation::TTL.from_now
    token = SecureRandom.hex(32) # 256-bit bearer secret, never persisted.
    @invitation.token_digest = ClientRequestInvitation.digest_for(token)

    if @invitation.save
      # Token is displayed once only. Never include in later GETs or exports.
      url = client_invitation_url(anchor: "token=#{token}")
      respond_to do |format|
        format.json do
          response.headers["Cache-Control"] = "no-store"
          response.headers["Referrer-Policy"] = "no-referrer"
          render json: { invitation_id: @invitation.id, url: url,
            preview_url: owner_invitation_path(@invitation),
            export_url: owner_invitation_path(@invitation, format: :json),
            history_html: invitation_history_html }, status: :created
        end
        format.html do
          flash[:issued_invitation_url] = url
          redirect_to owner_invitations_path, notice: I18n.t("e2.invitation_issued"), flash: { wa_dialog_outcome: "replace" }
        end
      end
    else
      respond_to do |format|
        format.json { render json: { errors: @invitation.errors.full_messages }, status: :unprocessable_entity }
        format.html { render :index, status: :unprocessable_entity }
      end
    end
  end

  # Owner-side review uses only stored IDs, never the once-only bearer token.
  def show
    @invitation = current_user.owner_workspace.client_request_invitations
      .includes(:owner_ai_entry).find_by(id: params[:id])
    return head :not_found unless @invitation

    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
    @owner_ai_result = @invitation.owner_ai_entry&.result if
      @invitation.owner_ai_entry&.status == "settled"
    @approved_document = @invitation.approved_document_for_owner!(current_user) if @invitation.document_bound?
    @recent_ai_drafts = (@invitation.document_bound? ? [] : owner_invitation_ai_entries.limit(8).to_a).select do |entry|
      entry.result.is_a?(Hash) && OwnerAi::PageActionRegistry.allowed?(:invitation, entry.result["purpose"])
    end

    respond_to do |format|
      format.html
      format.json do
        payload = {
          type: "rails_calendar_invitation_v1",
          invitation_id: @invitation.id,
          reissued_from_invitation_id: @invitation.reissued_from_invitation_id,
          title: @invitation.seed_title,
          project_category: @invitation.seed_project_type,
          owner_hypothesis: @invitation.seed_goal,
          approved_client_preview: @invitation.approved_client_preview,
          selected_services: @invitation.published_versions.map(&:title),
          selected_technologies: @invitation.brief_selections,
          delegated_decisions: @invitation.brief_decisions,
          owner_notes: @invitation.brief_notes,
          ai_draft: @owner_ai_result&.slice("heading", "draft", "questions", "cautions", "next_step")
        }
        if @invitation.document_bound?
          payload[:approved_client_preview] = @approved_document
          payload[:document_number] = @invitation.invitation_draft_revision.number
          payload[:client_digest] = @invitation.approved_document_digest
        end
        send_data JSON.pretty_generate(payload), filename: "rails-calendar-invitation-#{@invitation.id}.json",
          type: "application/json", disposition: "attachment"
      end
    end
  rescue InvitationDraftRevision::IntegrityError
    head :conflict
  end

  def attach_ai_draft
    invitation = current_user.owner_workspace.client_request_invitations.find_by(id: params[:id])
    return head :not_found unless invitation
    return head :conflict if invitation.document_bound?

    candidate = owner_invitation_ai_entries.find_by(id: params[:entry_id])
    return head :not_found unless candidate &&
      OwnerAi::PageActionRegistry.allowed?(:invitation, candidate.result["purpose"])
    invitation.update!(owner_ai_entry: candidate)
    redirect_to owner_invitation_path(invitation), notice: I18n.t("e2_handoff.linked"), flash: { wa_dialog_outcome: "replace" }
  end

  # E2.2: a real, journalled provider draft for this page. No changes are
  # applied to the invitation, and no cost is incurred without a fresh consent.
  # Fetch callers render this result in-place for an explicit human review.
  def ai_draft
    @workspace = current_user.owner_workspace
    response.headers["Cache-Control"] = "no-store"
    operation = params[:operation].to_s
    unless OwnerAi::PageActionRegistry.allowed?(:invitation, operation)
      return render json: { error: "unsupported_operation" }, status: :unprocessable_entity
    end
    unless params[:paid_consent] == "1"
      return render json: { error: "consent_required" }, status: :unprocessable_entity
    end

    title = params[:seed_title].to_s.strip
    goal = params[:seed_goal].to_s.strip
    selections = params[:brief_selections]
    selections = selections.to_unsafe_h if selections.respond_to?(:to_unsafe_h)
    selections ||= {}
    unless title.length.between?(5, 120) && goal.length.between?(10, 1200) &&
           InvitationBriefTaxonomy.valid?(selections)
      return render json: { error: "invalid_brief" }, status: :unprocessable_entity
    end

    service_ids = Array(params[:service_version_ids]).reject(&:blank?)
    unless service_ids.length <= 6 &&
           service_ids.uniq == service_ids &&
           service_ids.all? { |id| id.to_s.match?(/\A[1-9]\d*\z/) }
      return render json: { error: "invalid_brief" }, status: :unprocessable_entity
    end
    published_versions = ServiceOfferingVersion.joins(:service_offering)
      .where(id: service_ids.map(&:to_i), service_offerings: { workspace_id: @workspace.id })
      .where("service_offerings.published_version_id = service_offering_versions.id").order(:id).to_a
    unless published_versions.size == service_ids.size
      return render json: { error: "invalid_brief" }, status: :unprocessable_entity
    end

    # Only user-approved form facts are projected into the paid provider call;
    # never pass session cookies, private files or other clients' content.
    plain = InvitationBriefTaxonomy.sections.flat_map do |group, allowed_keys|
      keys = Array(selections[group]) & allowed_keys
      keys.empty? ? [] : ["#{group}: #{keys.join(", ")}"]
    end
    ai_input = [
      "Fictional preliminary invitation only. Do not claim a contract or promise cost.",
      "Owner task: #{title}",
      "Owner's reviewed brief: #{goal}",
      *plain,
      "Selected published owner services: #{published_versions.map(&:title).join(", ")}"
    ].join("\n")
    if ai_input.length > 1200
      return render json: { error: "brief_too_long" }, status: :unprocessable_entity
    end

    entry = OwnerAi::Composer.new(workspace: @workspace).generate!(
      operation: operation, brief: ai_input
    )
    result = entry.result
    render json: {
      id: entry.id, heading: result["heading"], draft: result["draft"],
      questions: result["questions"], cautions: result["cautions"],
      next_step: result["next_step"],
      review_url: owner_ai_assistant_path(entry_id: entry.id, operation: operation)
    }, status: :ok
  rescue OwnerAi::Composer::Unavailable
    render json: { error: "provider_unavailable" }, status: :service_unavailable
  end

  def revoke
    invite = current_user.owner_workspace&.client_request_invitations&.find_by(id: params[:id])
    return head :not_found unless invite
    outcome = invite.with_lock do
      if invite.claimed_at.present?
        :claimed
      else
        invite.update!(revoked_at: Time.current) unless invite.revoked_at.present?
        :revoked
      end
    end
    return head :conflict if outcome == :claimed
    redirect_to owner_invitations_path, notice: I18n.t("e2.revoked"), flash: { wa_dialog_outcome: "replace" }
  end

  private

  # Local pilot only; exact known address, no account directory or search API.
  def issue_addressed(email, recipient: nil)
    key = params[:delivery_key].to_s
    return addressed_error unless email.length <= 254 && email.match?(URI::MailTo::EMAIL_REGEXP) &&
      key.match?(/\A[0-9a-f]{32}\z/)
    if SignupRateWindow.blocked?(purpose: "addressed_invite_owner",
      identifier: current_user.id.to_s, seconds: 60, limit: 10)
      return head :too_many_requests
    end
    recipient ||= User.find_by(email: email, role: "client")
    return addressed_error unless recipient&.verified_client?

    outcome = @workspace.with_lock do
      existing = @workspace.client_request_invitations.find_by(delivery_key: key)
      if existing
        !existing.document_bound? && existing.recipient_user_id == recipient.id ? existing : nil
      elsif @workspace.workspace_contacts.find_by(client_user_id: recipient.id)&.invitations_paused?
        nil
      else
        @invitation.assign_attributes(recipient_user: recipient, delivery_key: key,
          expires_at: ClientRequestInvitation::TTL.from_now,
          token_digest: ClientRequestInvitation.digest_for(SecureRandom.hex(32)))
        @invitation.save ? @invitation : nil
      end
    end
    return addressed_error unless outcome
    respond_to do |format|
      format.json do
        response.headers["Cache-Control"] = "no-store"
        render json: { invitation_id: outcome.id, redirect_url: owner_invitation_path(outcome) }, status: :created
      end
      format.html do
        redirect_to owner_invitation_path(outcome), notice: I18n.t("addressed_invitation.delivered"), status: :see_other
      end
    end
  end

  def addressed_error
    @invitation.errors.add(:base, I18n.t("addressed_invitation.unavailable")) if @invitation.errors.empty?
    respond_to do |format|
      format.json { render json: { errors: @invitation.errors.full_messages }, status: :unprocessable_entity }
      format.html { render :index, status: :unprocessable_entity }
    end
  end

  def require_pilot!
    head :not_found unless ClientRequestPilot.enabled?(request: request)
  end

  def require_owner!
    return redirect_to sign_in_path unless owner_signed_in?
    head :not_found unless current_user.owner_workspace
  end

  def invitation_history_html
    render_to_string(partial: "owner_invitations/history", formats: [:html],
      locals: { invitations: @workspace.client_request_invitations.order(created_at: :desc, id: :desc).limit(50) })
  end

  def load_index
    @workspace = current_user.owner_workspace
    @invitations = @workspace.client_request_invitations.order(created_at: :desc).limit(50)
    # Only clients already associated with this workspace, never a global directory.
    @known_contacts = @workspace.workspace_contacts.joins(:client_user).includes(:client_user)
      .where(users: { role: "client" }).where.not(users: { email_verified_at: nil }).order("users.email").limit(100)
    @offerings = @workspace.service_offerings.where.not(published_version_id: nil)
      .includes(:published_version).order(:position, :id)
  end

  def owner_invitation_ai_entries
    profile = current_user.owner_workspace.professional_profile
    return AiSpendEntry.none unless profile
    profile.ai_spend_entries
      .where(status: "settled", operation: OwnerAi::Composer::VERSION)
      .order(id: :desc)
  end

  def proposal_params
    params.require(:proposal).permit(:seed_title, :seed_goal, :seed_project_type)
  end
end
