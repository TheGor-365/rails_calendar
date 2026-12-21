# Owner-only local pilot: immutable, source-traced candidates from saved client answers.
# This is a deterministic draft stage, not AI approval and not a contract.
class OwnerRequirementsController < ApplicationController
  before_action :require_owner!
  before_action :require_local_pilot!
  before_action :load_intake!

  def show
    if @intake.client_request_invitation&.document_bound? && (request.format.json? || contextual_request?)
      load_contextual_page
      if request.format.json?
        summary = @requirement_history.map do |entry|
          entry.merge(changes: entry[:changes]&.map { |change| change.slice(:id, :kind, :fields) })
        end
        return render json: @engineering.merge("requirement_history" => summary)
      end
      return render :contextual
    end

    @scope_revision = @intake.latest_scope_revision
    @set = @intake.latest_requirement_set
    @history = @intake.intake_requirement_sets.includes(:intake_scope_revision)
      .order(version: :desc).limit(12).to_a
    # Load one preceding snapshot per visible revision, including the
    # predecessor of the oldest item in the paginated history.
    predecessor_versions = @history.filter_map { |set| set.version - 1 if set.version > 1 }
    predecessors = @intake.intake_requirement_sets.where(version: predecessor_versions).index_by(&:version)
    @history_diffs = @history.to_h do |set|
      previous = predecessors[set.version - 1]
      changes = if set.version == 1 || previous
        Intake::RequirementRevisionDiff.new(previous: previous, current: set).changes
      end
      [set.version, changes]
    end
    response.headers["Cache-Control"] = "private, no-store"
  rescue Intake::ContextualDiscovery::Invalid, InvitationDraftRevision::IntegrityError, ActiveRecord::RecordNotFound
    head :conflict
  end

  def create
    if contextual_request? || (request.format.json? && @intake.client_request_invitation&.document_bound?)
      response.headers["Cache-Control"] = "private, no-store"
      set = Intake::PersistContextualRequirements.call(intake: @intake, owner: current_user,
        receipt_digest: params[:receipt_digest])
      if request.format.json?
        return render json: { id: set.id, version: set.version, receipt_digest: set.receipt_digest }
      end
      return redirect_to owner_requirements_path(@intake), notice: t("e23_requirements.saved"), status: :see_other
    end
    result = @intake.with_lock do
      scope_revision = @intake.latest_scope_revision
      next :no_answers unless scope_revision

      previous = @intake.latest_requirement_set
      next :unchanged if previous&.intake_scope_revision_id == scope_revision.id

      rows = Intake::RequirementCandidates.new(
        scope_revision: scope_revision, previous_sets: @intake.intake_requirement_sets.order(:version).to_a
      ).build
      next :no_answers if rows.empty?

      @intake.intake_requirement_sets.create!(
        version: (previous&.version || 0) + 1,
        intake_scope_revision: scope_revision,
        requirements: rows
      )
      :saved
    end

    case result
    when :no_answers
      redirect_to owner_requirements_path(@intake), alert: I18n.t("e23_requirements.no_answers"), status: :see_other
    when :unchanged
      redirect_to owner_requirements_path(@intake), notice: I18n.t("e23_requirements.unchanged"), status: :see_other
    else
      redirect_to owner_requirements_path(@intake), notice: I18n.t("e23_requirements.saved"), status: :see_other
    end
  rescue Intake::ContextualDiscovery::Invalid, InvitationDraftRevision::IntegrityError, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound
    head :conflict
  end

  # Only review already extracted source-traced rows. IDs and sources
  # are inherited from the stored revision, never from browser parameters.
  def update
    return update_contextual_review if contextual_request?
    result = @intake.with_lock do
      current = @intake.latest_requirement_set
      next :missing unless current
      next :stale unless params[:base_version].to_s == current.version.to_s
      next :stale unless current.intake_scope_revision_id == @intake.latest_scope_revision&.id

      incoming = params[:edits]
      next :invalid unless incoming.is_a?(ActionController::Parameters)
      submitted = incoming.to_unsafe_h
      next :invalid unless submitted.keys.sort == (0...current.requirements.size).map(&:to_s).sort

      rows = current.requirements.each_with_index.map do |row, i|
        entry = submitted.fetch(i.to_s)
        next nil unless entry.is_a?(Hash) && entry.keys.sort == %w[acceptance_criteria statement status]
        statement = entry["statement"].to_s.strip
        status = entry["status"].to_s
        criteria = entry["acceptance_criteria"].to_s.lines.map(&:strip).reject(&:empty?)
        next nil if statement.blank? || statement.length > 1600 ||
          !%w[suggested unknown excluded].include?(status) ||
          criteria.length > 8 || criteria.any? { |text| text.length > 500 }
        row.merge("statement" => statement, "status" => status, "acceptance_criteria" => criteria)
      end
      next :invalid if rows.any?(&:nil?)
      additional = params[:new_requirement]
      if additional.present?
        next :invalid unless additional.is_a?(ActionController::Parameters)
        proposed = additional.to_unsafe_h
        next :invalid unless proposed.keys.sort == %w[acceptance_criteria section statement]
        text = proposed["statement"].to_s.strip
        if text.present?
          section = proposed["section"].to_s
          criteria = proposed["acceptance_criteria"].to_s.lines.map(&:strip).reject(&:empty?)
          allowed_sections = current.requirements.map { |row| row.dig("source", "section") }
          next :invalid if rows.length >= 96 || !allowed_sections.include?(section) ||
            text.length > 1600 || criteria.length > 8 ||
            criteria.any? { |value| value.length > 500 }
          next_id = current.requirements.filter_map { |row| row["id"].split("-").last.to_i }.max.to_i + 1
          rows << {
            "id" => format("R-%03d", next_id),
            "source" => {
              "type" => "intake_scope_revision",
              "revision_id" => current.intake_scope_revision_id,
              "section" => section
            },
            "statement" => text,
            "status" => "suggested",
            "acceptance_criteria" => criteria
          }
        end
      end
      next :unchanged if rows == current.requirements

      @intake.intake_requirement_sets.create!(
        version: current.version + 1,
        intake_scope_revision: current.intake_scope_revision,
        requirements: rows
      )
      :saved
    end

    case result
    when :saved
      redirect_to owner_requirements_path(@intake), notice: t("e23_requirements.review_saved"), status: :see_other
    when :unchanged
      redirect_to owner_requirements_path(@intake), notice: t("e23_requirements.unchanged"), status: :see_other
    when :stale
      redirect_to owner_requirements_path(@intake), alert: t("e23_requirements.stale"), status: :see_other
    when :missing
      redirect_to owner_requirements_path(@intake), alert: t("e23_requirements.no_answers"), status: :see_other
    else
      redirect_to owner_requirements_path(@intake), alert: t("e23_requirements.invalid_review"), status: :see_other
    end
  rescue Intake::ContextualDiscovery::Stale, InvitationDraftRevision::IntegrityError, ActiveRecord::RecordInvalid
    head :conflict
  rescue Intake::ContextualDiscovery::Invalid
    head :unprocessable_entity
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  private

  # HTML and JSON share the same bounded operation, never the legacy editor.
  # Only a current, authorized, saved source may become an editable form.
  def load_contextual_page(requirement_id = params[:requirement_id])
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
    @set = @intake.latest_requirement_set
    @current_set = @set&.contextual? && @set.contextual_source_current?
    @engineering = if @current_set
      Intake::ContextualEngineeringDraft.from_saved_set(intake: @intake, owner: current_user,
        set_id: @set.id, version: @set.version)
    else
      Intake::ContextualEngineeringDraft.for_owner(intake: @intake, owner: current_user).merge(
        "source_state" => @set&.contextual? ? "stale" : "unsaved",
        "saved_requirement_id" => nil, "saved_requirement_version" => nil)
    end
    history = @intake.intake_requirement_sets.where.not(client_request_invitation_id: nil)
      .order(version: :desc).limit(12).to_a
    predecessors = @intake.intake_requirement_sets.where(version: history.map { |set| set.version - 1 }).index_by(&:version)
    @requirement_history = history.map do |set|
      previous = predecessors[set.version - 1]
      changes = if set.contextual_source_current? && (set.version == 1 ||
          (previous&.contextual? && previous.contextual_source_current?))
        Intake::RequirementRevisionDiff.new(previous: previous, current: set).changes
      end
      { id: set.id, version: set.version, created_at: set.created_at.iso8601, changes: changes }
    end
    return if request.format.json?

    @submitted_context = Intake::ContextualDiscovery.submitted_for_owner(intake: @intake, owner: current_user)
    @active_requirement = @set.requirements.find { |row| row.fetch("id") == requirement_id } if @current_set
  end

  def update_contextual_review
    return head :conflict unless (request.format.html? || request.format.json?) &&
      params[:review].is_a?(ActionController::Parameters)

    review = params[:review].to_unsafe_h
    return head :unprocessable_entity unless review.keys.sort == %w[disposition note requirement_id]

    raw_version = params[:base_version].to_s
    return head :unprocessable_entity unless raw_version.match?(/\A[1-9]\d{0,8}\z/)

    set = Intake::ContextualOwnerReview.call(intake: @intake, owner: current_user,
      receipt_digest: params[:receipt_digest], base_version: raw_version.to_i,
      requirement_id: review["requirement_id"], disposition: review["disposition"], note: review["note"])
    response.headers["Cache-Control"] = "private, no-store"
    if request.format.json?
      return render json: { id: set.id, version: set.version, receipt_digest: set.receipt_digest }
    end

    redirect_to owner_requirements_path(@intake, requirement_id: review["requirement_id"], anchor: "owner-requirement-review"),
      notice: t("e23_requirements.review_saved"), status: :see_other
  rescue Intake::ContextualDiscovery::Stale
    render_contextual_review_error(review, :conflict, "stale")
  rescue Intake::ContextualDiscovery::Invalid
    render_contextual_review_error(review, :unprocessable_entity, "invalid")
  end

  def render_contextual_review_error(review, status, message)
    return head status if request.format.json?

    @intake.reload
    load_contextual_page(review["requirement_id"])
    @review_error = t("contextual_owner_review.#{message}")
    note = review["note"]
    note = nil unless note.is_a?(String) && note.length <= Intake::ContextualOwnerReview::MAX_NOTE
    if @active_requirement && params[:receipt_digest] == @set.receipt_digest
      allowed = Intake::ContextualOwnerReview::ACTIONS.fetch(@active_requirement.fetch("status"))
      @attempted_review = { "note" => note, "disposition" => (review["disposition"] if allowed.include?(review["disposition"])) }
    else
      # A changed receipt cannot inherit a pending decision. Keep the bounded
      # note visible for recovery, not as a prefilled mutation on a new source.
      @unbound_review_note = note
    end
    render :contextual, status: status
  end

  def contextual_request?
    return false unless @intake.client_request_invitation&.document_bound?
    prefix = Intake::ContextualDiscovery::PREFIX
    @intake.intake_requirement_sets.where.not(client_request_invitation_id: nil).exists? ||
      @intake.intake_answers.where("left(question_key, ?) = ?", prefix.length, prefix).exists?
  end

  def require_owner!
    head :not_found unless owner_signed_in?
  end

  def require_local_pilot!
    head :not_found unless (Rails.env.development? || Rails.env.test?) &&
      ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] == "true"
  end

  def load_intake!
    # Never turn a missing owner workspace into a workspace_id: NULL query:
    # unassigned legacy requests are not an owner's private tenant.
    workspace = current_user.owner_workspace
    return head :not_found unless workspace

    @intake = ProjectIntake.submitted_for_owner.where(workspace_id: workspace.id).find_by(id: params[:id])
    head :not_found unless @intake
  end
end
