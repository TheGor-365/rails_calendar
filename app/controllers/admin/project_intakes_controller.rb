module Admin
  class ProjectIntakesController < ApplicationController
    before_action :require_admin!
    before_action :set_intake, only: %i[draft_spec approve_spec edit_spec revise_spec plan]

    def index
      @incoming_total_count = intake_scope.count
      workspace = current_user.owner_workspace if owner_signed_in?
      if workspace && ClientRequestPilot.enabled?(request: request)
        response.headers["Cache-Control"] = "no-store"
        @invitation_draft_count = workspace.invitation_draft_sessions.count
        @invitation_drafts = workspace.invitation_draft_sessions.order(updated_at: :desc, id: :desc).limit(5)
      end
      @intakes = intake_scope.order(created_at: :desc, id: :desc).limit(50)
      invitations = owner_signed_in? ? current_user.owner_workspace&.client_request_invitations : nil
      invitations ||= ClientRequestInvitation.none
      @outgoing_total_count = invitations.count
      @outgoing_invitations = invitations.includes(:project_intake).order(created_at: :desc, id: :desc).limit(30)
      @unread_intake_ids = owner_signed_in? ?
        OwnerIntakeInbox.unread_for(owner: current_user).where(id: @intakes.map(&:id)).pluck(:id) : []
      @unread_incoming_count = owner_signed_in? ? OwnerIntakeInbox.unread_for(owner: current_user).count : 0
      @outgoing_attention_count = invitations.where.not(claimed_at: nil)
        .where(revoked_at: nil).count
    end

    def draft_spec
      # A contextual receipt is not a client-authored goal. The legacy
      # template/provider must not interpret it as the agreed requirements.
      return head :conflict if contextual_spec_pending?
      return head :conflict if @intake.client_message_count.zero?

      content, source = Intake::Grok.new(@intake).draft_spec
      @intake.with_lock do
        version = @intake.intake_spec_versions.maximum(:version).to_i + 1
        @intake.intake_spec_versions.create!(
          version: version, document: content, source: source
        )
        @intake.update!(status: "draft_spec")
      end
      redirect_to project_intake_path(@intake),
                  notice: I18n.t("intake.flash_spec_drafted", source: source == "grok" ? "Grok" : "Demo template")
    end

    def approve_spec
      spec = @intake.latest_spec
      return head :conflict unless spec && @intake.status == "draft_spec"

      spec.update!(owner_approved_at: Time.current)
      @intake.update!(status: "owner_approved")
      redirect_to project_intake_path(@intake),
                  notice: I18n.t("intake.flash_spec_approved", version: spec.version)
    end

    def edit_spec
      @spec = @intake.latest_spec
      return head :conflict unless @spec && @intake.status == "draft_spec" && !@spec.approved?
    end

    def revise_spec
      expected_version = params[:expected_version].to_s
      return head :conflict unless expected_version.match?(/\A[1-9]\d{0,8}\z/)

      # Human review creates a NEW revision. Previous versions remain unchanged
      # and retain their original AI/template attribution and publication dates.
      revised = build_revised_document
      return render_invalid_review(revised) unless revised

      outcome = @intake.with_lock do
        current = @intake.latest_spec
        if @intake.status != "draft_spec" || current.nil? ||
           current.approved? || current.version != expected_version.to_i
          :conflict
        else
          version = @intake.intake_spec_versions.new(
            version: current.version + 1,
            source: "human",
            document: revised
          )
          if version.save
            :saved
          else
            @review_errors = version.errors.full_messages
            :invalid
          end
        end
      end

      case outcome
      when :saved
        redirect_to project_intake_path(@intake), notice: I18n.t("intake.flash_revised")
      when :conflict
        head :conflict
      else
        @spec = @intake.latest_spec
        render :edit_spec, status: :unprocessable_entity
      end
    end

    # A human picks a tentative start date. Durations are only proposed by
    # the reviewed spec. Every schedule is private to this intake.
    def plan
      spec = @intake.latest_spec
      return head :conflict unless spec&.approved? && %w[owner_approved client_reviewed].include?(@intake.status)
      return head :unprocessable_entity unless params[:confirm_plan] == "1"

      start = Date.iso8601(params[:start_date].to_s)
      return head :unprocessable_entity unless start.year.between?(2000, 2100)

      phases = spec.document["milestones"]
      return head :unprocessable_entity unless phases.is_a?(Array) && phases.length.between?(1, 6)
      return head :unprocessable_entity unless phases.all? do |phase|
        phase.is_a?(Hash) &&
          phase["title"].is_a?(String) && phase["title"].length.between?(1, 100) &&
          phase["description"].is_a?(String) && phase["description"].length.between?(1, 240) &&
          phase["suggested_work_days"].is_a?(Integer) &&
          phase["suggested_work_days"].between?(1, 30)
      end

      @intake.with_lock do
        return head :conflict if @intake.project_milestones.exists?

        next_day = next_work_day(start)
        phases.each_with_index do |phase, position|
          first_day = next_day
          last_day = first_day
          (phase.fetch("suggested_work_days") - 1).times { last_day = next_work_day(last_day + 1.day) }

          @intake.project_milestones.create!(
            intake_spec_version: spec,
            position: position + 1,
            title: phase.fetch("title"),
            description: phase.fetch("description"),
            suggested_work_days: phase.fetch("suggested_work_days"),
            start_on: first_day, end_on: last_day, status: "proposed"
          )
          next_day = next_work_day(last_day + 1.day)
        end
      end
      redirect_to project_intake_path(@intake),
                  notice: I18n.t("intake.flash_plan_created")
    rescue Date::Error, TypeError
      head :unprocessable_entity
    end

    private

    def contextual_spec_pending?
      invitation = @intake.client_request_invitation
      return false unless invitation&.document_bound?

      prefix = Intake::ContextualDiscovery::PREFIX
      typed = @intake.intake_answers.where("left(question_key, ?) = ?", prefix.length, prefix).exists?
      # Preserve the already-submitted legacy bound flow, but fail closed on
      # an incomplete/corrupt typed receipt even if its answer rows are absent.
      typed || !ClientRequestInvitation::FACT_KEYS.all? { |key|
        %w[confirmed unknown].include?(invitation.fact_state(key))
      }
    end

    def next_work_day(date)
      day = date
      day += 1.day while day.saturday? || day.sunday?
      day
    end

    SECTION_LIMITS = {
      "goals" => 8,
      "deliverables" => 12,
      "acceptance_criteria" => 12,
      "unknowns" => 10,
      "exclusions" => 10
    }.freeze

    def build_revised_document
      form = params.require(:review).permit(:summary, *SECTION_LIMITS.keys.map(&:to_sym))
      summary = form[:summary].to_s.strip
      return nil if summary.blank? || summary.length > 1200

      source_document = @intake.latest_spec&.document
      return nil unless source_document.is_a?(Hash)

      document = source_document.deep_dup
      document["summary"] = summary
      SECTION_LIMITS.each do |key, max_items|
        raw = form[key].to_s
        return nil if raw.length > 5000

        lines = raw.split(/\r?\n/).map(&:strip).reject(&:blank?)
        return nil if lines.length > max_items || lines.any? { |line| line.length > 250 }
        document[key] = lines
      end
      document
    end

    def render_invalid_review(_revised)
      @spec = @intake.latest_spec
      @review_errors = [I18n.t("intake.flash_invalid_review")]
      render :edit_spec, status: :unprocessable_entity
    end

    def set_intake
      @intake = intake_scope.find_by(id: params[:id])
      head :not_found unless @intake
    end

    def intake_scope
      return ProjectIntake.submitted_for_owner unless owner_signed_in?
      assigned = ProjectIntake.submitted_for_owner.where(workspace_id: current_user.owner_workspace&.id)
      User.where(role: "owner").count == 1 ? assigned.or(ProjectIntake.submitted_for_owner.where(workspace_id: nil)) : assigned
    end
  end
end
