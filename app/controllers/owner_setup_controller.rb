class OwnerSetupController < ApplicationController
  DISCOVERY_QUALITY_PAGE_SIZE = 20

  before_action :require_owner!
  before_action :set_professional_profile

  def show
    @answers = @profile.owner_interview_answers.index_by(&:section_key)
    key = params[:step].presence || OwnerIntelligence::Catalog::KEYS.find { |item| !@answers.key?(item) }
    return redirect_to(owner_setup_review_path) unless key
    return head :not_found unless OwnerIntelligence::Catalog::KEYS.include?(key)

    @current_key = key
    @question = OwnerIntelligence::Catalog.question(key)
    @answer = @answers[key] || @profile.owner_interview_answers.build(section_key: key)
  end

  def update
    key = params[:section_key].to_s
    return head :not_found unless OwnerIntelligence::Catalog::KEYS.include?(key)

    submitted = params.require(:owner_answer).permit(:notes, :unsure, selected_options: [])
    choices = Array(submitted[:selected_options]).map(&:to_s).map(&:strip).reject(&:blank?).uniq
    notes = submitted[:notes].to_s.strip
    unsure = submitted[:unsure] == "1"

    if choices.empty? && notes.empty? && !unsure
      return render_invalid_answer(key, choices, notes, unsure, "owner_setup.answer_required")
    end

    @profile.with_lock do
      answer = @profile.owner_interview_answers.find_or_initialize_by(section_key: key)
      answer.assign_attributes(selected_options: choices, notes: notes, unsure: unsure)
      if answer.new_record? || answer.changed?
        answer.revision = answer.new_record? ? 1 : answer.revision + 1
        answer.save!
        answer.owner_interview_answer_revisions.create!(
          revision: answer.revision, snapshot: answer.snapshot
        )
        # Previously approved versions remain immutable; new answers are drafts.
        @profile.update!(onboarding_state: "draft") if @profile.onboarding_state != "draft"
      end
    end

    next_index = OwnerIntelligence::Catalog::KEYS.index(key) + 1
    destination = OwnerIntelligence::Catalog::KEYS[next_index]
    redirect_to(destination ? owner_setup_path(step: destination) : owner_setup_review_path,
                notice: t("owner_setup.saved"), flash: { wa_dialog_outcome: "advance" })
  rescue ActiveRecord::RecordInvalid, ActionController::ParameterMissing
    render_invalid_answer(key, choices || [], notes.to_s, unsure == true, "owner_setup.invalid_answer")
  end

  def review
    unless @profile.interview_complete?
      return redirect_to(owner_setup_path, alert: t("owner_setup.complete_first"))
    end
    @answers = @profile.owner_interview_answers.index_by(&:section_key)
    @suggestion = @profile.fresh_ai_suggestion? ? @profile.ai_suggestion : {}
    @ai_enabled = OwnerIntelligence::Grok.enabled?
    @spend = AiSpendLedger.spend_summary
  end

  def suggest
    return redirect_to(owner_setup_path, alert: t("owner_setup.complete_first")) unless @profile.interview_complete?
    return redirect_to(owner_setup_review_path, alert: t("owner_setup.consent_required")) unless params[:ai_consent] == "1"

    OwnerIntelligence::Grok.new(@profile).suggest!
    redirect_to owner_setup_review_path, notice: t("owner_setup.ai_ready"), flash: { wa_dialog_outcome: "replace" }
  rescue OwnerIntelligence::Grok::Unavailable
    redirect_to owner_setup_review_path, alert: t("owner_setup.ai_unavailable")
  end

  def approve
    if @profile.professional_capability_corrections.exists?
      return redirect_to(owner_capabilities_path, alert: t("capability_review.pending_first"))
    end
    return redirect_to(owner_setup_path, alert: t("owner_setup.complete_first")) unless @profile.interview_complete?
    return redirect_to(owner_setup_review_path, alert: t("owner_setup.confirm_required")) unless params[:confirmation] == "1"

    permitted = params.require(:professional_profile).permit(:headline, :private_summary, :public_summary)
    headline = permitted[:headline].to_s.strip
    private_summary = permitted[:private_summary].to_s.strip
    public_summary = permitted[:public_summary].to_s.strip
    unless headline.length.between?(5, 160) && private_summary.length.between?(10, 1500) &&
           public_summary.length <= 1000
      return redirect_to(owner_setup_review_path, alert: t("owner_setup.invalid_profile"))
    end

    @profile.with_lock do
      payload = OwnerIntelligence::Compiler.build(
        profile: @profile, headline: headline, private_summary: private_summary,
        public_summary: public_summary
      )
      OwnerIntelligence::CapabilityRevision.preserve_overrides!(
        payload, previous_snapshot: @profile.approved_snapshot
      )
      version = @profile.professional_context_snapshots.maximum(:version).to_i + 1
      digest = Digest::SHA256.hexdigest(JSON.generate(payload))

      @profile.professional_context_snapshots.create!(
        version: version, payload: payload, digest: digest, approved_at: Time.current
      )
      payload.fetch("capabilities").each do |item|
        @profile.professional_capabilities.create!(
          snapshot_version: version, domain: item.fetch("domain"),
          delivery_mode: item.fetch("delivery_mode"),
          experience_claim: item.fetch("experience_claim"),
          evidence_status: item.fetch("evidence_status"),
          willingness: item.fetch("willingness"),
          privacy_scope: item.fetch("privacy_scope"),
          review_required: item.fetch("review_required"),
          conditions: item.fetch("conditions")
        )
      end
      @profile.work_policies.create!(
        snapshot_version: version,
        hard_no_go: payload.fetch("hard_no_go"),
        work_preferences: payload.fetch("work_preferences"),
        notes: @profile.owner_interview_answers.find_by(section_key: "D")&.notes.to_s
      )
      @profile.update!(headline: headline, private_summary: private_summary,
                       public_summary: public_summary, onboarding_state: "approved")
    end
    # Proposed services are derived only after the profile vN is approved.
    # Errors do not roll back the already committed owner-approved snapshot.
    begin
      OwnerServices::AutoCatalogue.new(workspace: @workspace).sync!
      redirect_to owner_practice_path, notice: t("owner_setup.approved"), flash: { wa_dialog_outcome: "replace" }
    rescue OwnerServices::Catalogue::PolicyError, ActiveRecord::RecordInvalid => error
      Rails.logger.warn("Automatic offering draft generation failed: #{error.class}")
      redirect_to owner_practice_path, alert: t("owner_services.auto_sync_blocked")
    end
  rescue ActiveRecord::RecordInvalid, ArgumentError, ActionController::ParameterMissing
    redirect_to owner_setup_review_path, alert: t("owner_setup.invalid_profile")
  end

  def practice
    @snapshot = @profile.approved_snapshot
    @capabilities = @snapshot ? @profile.professional_capabilities.where(snapshot_version: @snapshot.version).order(:domain) : []
    @policy = @snapshot ? @profile.work_policies.find_by(snapshot_version: @snapshot.version) : nil
    if params[:workflow] == "profile_discovery"
      response.headers["Cache-Control"] = "private, no-store"
      if params.key?(:revision_id) || params[:history] == "1"
        raise ActiveRecord::RecordNotFound if %i[quality_rubric quality_page commercial skill_ids case_ids service_ids policy_ids commercial_select candidate_id commercial_page case_detail_id].any? { |key| params.key?(key) }
        load_discovery_history
      else
        load_discovery
      end
    end
  rescue ActiveRecord::RecordNotFound
    head :not_found
  rescue OwnerIntelligence::ProfessionalDiscovery::Conflict
    head :conflict
  end

  # Only saved choices from the current owner's canonical plan are accepted.
  # This endpoint never accepts model output or invokes a paid provider.
  def save_discovery_answer
    permitted = params.permit(:source_digest, :base_revision, :question_id, :option_id, :note, option_ids: [])
    version = Integer(permitted[:base_revision].to_s, 10, exception: false)
    return head :unprocessable_entity unless version && version.positive? && version <= 1_000_000
    return head :unprocessable_entity if permitted[:option_id].present? && permitted[:option_ids].present?
    selected = permitted[:option_id].present? ? [permitted[:option_id]] : Array(permitted[:option_ids]).reject(&:blank?)
    service = discovery_service
    current = service.read
    command = adaptive_discovery?(current) ? :save_adaptive_answer! : :save_answer!
    arguments = { source_digest: permitted[:source_digest], base_revision: version,
      question_id: permitted[:question_id], selected: selected, note: permitted[:note].to_s }
    if params.key?(:assessments)
      raw = params[:assessments]
      return head :unprocessable_entity unless command == :save_adaptive_answer! &&
        raw.is_a?(ActionController::Parameters)
      keys = raw.keys
      return head :unprocessable_entity unless keys.size <= 5 &&
        keys.all? { |key| /\AO-[1-5]\z/.match?(key) } &&
        keys.all? { |key| raw[key].nil? || (raw[key].is_a?(String) && raw[key].length <= 32) }
      assessments = keys.to_h { |key| [key, raw[key] == "" ? nil : raw[key]] }
      # No-op on old, unassessed answers: a displayed unset control alone is not an assessment.
      previous = current.dig("plan", "answers", permitted[:question_id], "assessment")
      # Validate keys even when every value is unset; don't silently accept forged choices.
      unless (assessments.keys - selected).empty?
        raise OwnerIntelligence::ProfessionalDiscovery::Invalid, "Assessment outside selected choices"
      end
      arguments[:assessments] = assessments if previous || assessments.values.any? { |value| !value.nil? }
    end
    if params.key?(:conditions)
      raw = params[:conditions]
      return head :unprocessable_entity unless command == :save_adaptive_answer! &&
        raw.is_a?(ActionController::Parameters)
      keys = raw.keys
      return head :unprocessable_entity unless keys.size <= 5 &&
        keys.all? { |key| /\AO-[1-5]\z/.match?(key) } &&
        keys.all? { |key| raw[key].nil? || (raw[key].is_a?(String) &&
          raw[key].length <= GuidedDiscovery::ChoiceCondition::MAX_LENGTH) }
      conditions = keys.to_h { |key| [key, raw[key]] }
      unless (conditions.keys - selected).empty?
        raise OwnerIntelligence::ProfessionalDiscovery::Invalid, "Condition outside selected choices"
      end
      previous_conditions = current.dig("plan", "answers", permitted[:question_id], "conditions")
      arguments[:conditions] = conditions if previous_conditions || conditions.values.any? { |value| value.present? }
    end
    service.public_send(command, **arguments)
    redirect_to owner_practice_path(workflow: "profile_discovery"), status: :see_other,
      flash: { wa_dialog_outcome: "advance" }
  rescue OwnerIntelligence::ProfessionalDiscovery::Conflict
    redirect_to owner_practice_path(workflow: "profile_discovery"), status: :see_other,
      alert: t("wa_profile_discovery.changed")
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid
    @snapshot = @profile.approved_snapshot
    @capabilities = @snapshot ? @profile.professional_capabilities.where(snapshot_version: @snapshot.version).order(:domain) : []
    @policy = @snapshot ? @profile.work_policies.find_by(snapshot_version: @snapshot.version) : nil
    params[:workflow] = "profile_discovery"
    load_discovery(question_id: permitted[:question_id])
    @discovery_attempt = { "selected" => selected || [], "note" => permitted[:note].to_s.first(GuidedDiscovery::Plan::MAX_NOTE) }
    @discovery_attempt["assessment"] = { "values" => assessments } if assessments
    @discovery_attempt["conditions"] = { "values" => conditions } if conditions
    flash.now[:alert] = t("wa_profile_discovery.invalid_answer")
    render :practice, status: :unprocessable_entity
  end

  # The transition is explicit and free. Keep the existing V1 draft and
  # exact recovery path until its owner chooses the local V2 workflow.
  def start_adaptive_discovery
    return head :not_found unless Rails.env.development? || Rails.env.test?
    version = discovery_base_revision
    return head :unprocessable_entity unless version && params[:confirmation] == "1"
    discovery_service.start_adaptive!(source_digest: params[:source_digest], base_revision: version,
      locale: params[:discovery_locale], confirmation: true)
    redirect_to owner_practice_path(workflow: "profile_discovery"), status: :see_other,
      flash: { wa_dialog_outcome: "advance" }
  rescue OwnerIntelligence::ProfessionalDiscovery::Conflict, OwnerIntelligence::ProfessionalDiscovery::Invalid
    redirect_to owner_practice_path(workflow: "profile_discovery"), status: :see_other,
      alert: t("wa_profile_discovery.adaptive.transition_blocked")
  end

  def refresh_discovery
    version = discovery_base_revision
    return head :unprocessable_entity unless version && version.positive?
    return head :unprocessable_entity unless params[:confirmation] == "1"
    service = discovery_service
    if adaptive_discovery?(service.read)
      permitted = params.permit(:expected_digest, retain_answer_ids: [])
      service.revalidate_adaptive_sources!(source_digest: params[:source_digest], base_revision: version,
        expected_digest: permitted[:expected_digest], retain_answer_ids: Array(permitted[:retain_answer_ids]).reject(&:blank?),
        confirmation: true)
    else
      service.refresh_stale!(source_digest: params[:source_digest], base_revision: version)
    end
    redirect_to owner_practice_path(workflow: "profile_discovery"), status: :see_other,
      notice: t("wa_profile_discovery.refreshed"), flash: { wa_dialog_outcome: "advance" }
  rescue OwnerIntelligence::ProfessionalDiscovery::Conflict, OwnerIntelligence::ProfessionalDiscovery::Invalid
    redirect_to owner_practice_path(workflow: "profile_discovery"), status: :see_other,
      alert: t("wa_profile_discovery.changed")
  end

  def recover_discovery
    version = discovery_base_revision
    return head :unprocessable_entity unless version
    discovery_generation(discovery_service.read).recover!(source_digest: params[:source_digest], base_revision: version,
      locale: params[:discovery_locale])
    redirect_to owner_practice_path(workflow: "profile_discovery"), status: :see_other,
      notice: t("wa_profile_discovery.recovered"), flash: { wa_dialog_outcome: "advance" }
  rescue OwnerIntelligence::ProfessionalDiscovery::Conflict, OwnerIntelligence::ProfessionalDiscovery::Invalid,
         OwnerIntelligence::DiscoveryGeneration::Unavailable, OwnerIntelligence::AdaptiveDiscoveryGeneration::Unavailable
    redirect_to owner_practice_path(workflow: "profile_discovery"), status: :see_other,
      alert: t("wa_profile_discovery.recovery_unavailable")
  end

  # One explicit, revision-bound paid round. GET and answer saves stay free.
  # The service independently enforces local-only / provider / continuity gates.
  def generate_discovery
    version = discovery_base_revision
    return head :unprocessable_entity unless version
    return head :unprocessable_entity unless params[:paid_consent] == "1"

    args = { source_digest: params[:source_digest], base_revision: version, locale: params[:discovery_locale] }
    generation = discovery_generation(discovery_service.read)
    unless generation.available?(**args)
      return redirect_to owner_practice_path(workflow: "profile_discovery"), status: :see_other,
        alert: t("wa_profile_discovery.generation_blocked")
    end
    generation.generate!(**args, paid_consent: true)
    redirect_to owner_practice_path(workflow: "profile_discovery"), status: :see_other,
      notice: t("wa_profile_discovery.generated"), flash: { wa_dialog_outcome: "advance" }
  rescue OwnerIntelligence::ProfessionalDiscovery::Conflict, OwnerIntelligence::ProfessionalDiscovery::Invalid,
         OwnerIntelligence::DiscoveryGeneration::Unavailable, OwnerIntelligence::AdaptiveDiscoveryGeneration::Unavailable
    redirect_to owner_practice_path(workflow: "profile_discovery"), status: :see_other,
      alert: t("wa_profile_discovery.generation_blocked")
  end

  # The ledger, not the browser, supplies the exact proposal.
  def extract_discovery_evidence
    binding = evidence_binding
    return head :unprocessable_entity unless binding && params[:paid_consent] == "1"
    adapter = discovery_extraction
    unless adapter.attempt_state(**binding) == "available"
      return redirect_to evidence_destination(binding), status: :see_other,
        alert: t("wa_profile_discovery.evidence.action_failed")
    end
    adapter.extract!(**binding, paid_consent: true)
    redirect_to evidence_destination(binding), status: :see_other, flash: { wa_dialog_outcome: "advance" }
  rescue OwnerIntelligence::ProfessionalDiscovery::Conflict, OwnerIntelligence::ProfessionalDiscovery::Invalid,
         OwnerIntelligence::AdaptiveEvidenceExtraction::Unavailable
    redirect_to evidence_destination(binding), status: :see_other, alert: t("wa_profile_discovery.evidence.action_failed")
  end

  def apply_discovery_evidence
    binding = evidence_binding
    return head :unprocessable_entity unless binding && params[:confirmation] == "1"
    raw = params[:decisions]
    return head :unprocessable_entity unless raw.nil? || raw.is_a?(ActionController::Parameters)
    decisions = raw ? raw.each_pair.to_h : {}
    return head :unprocessable_entity unless decisions.size <= GuidedDiscovery::EvidenceReview::MAX_BATCH + GuidedDiscovery::AdaptivePlan::MAX_ENTITY_BATCH + GuidedDiscovery::AdaptiveEvidenceContext::MAX_ANSWERS
    return head :unprocessable_entity unless decisions.keys.all? { |id| id.match?(/\A(?:[FP]|SD)-[0-9a-f]{64}\z/) } &&
      decisions.values.all? { |decision| %w[accept reject].include?(decision) }
    allowed = params.permit(:expected_digest, :recovery_request_digest)
    discovery_service.apply_adaptive_extraction!(**binding, expected_digest: allowed[:expected_digest],
      recovery_request_digest: allowed[:recovery_request_digest].presence, decisions: decisions, confirmation: true)
    redirect_to owner_practice_path(workflow: "profile_discovery", review: 1), status: :see_other,
      notice: t("wa_profile_discovery.evidence.saved"), flash: { wa_dialog_outcome: "advance" }
  rescue OwnerIntelligence::ProfessionalDiscovery::Conflict, OwnerIntelligence::ProfessionalDiscovery::Invalid
    redirect_to evidence_destination(binding), status: :see_other, alert: t("wa_profile_discovery.evidence.invalid")
  end

  def confirm_discovery_inventory
    binding = inventory_binding
    return head :unprocessable_entity unless binding && params[:confirmation] == "1"

    discovery_service.confirm_adaptive_inventory!(**binding, expected_digest: params[:expected_digest], confirmation: true)
    redirect_to inventory_destination(binding[:kind]), status: :see_other,
      notice: t("wa_profile_discovery.inventory.saved"), flash: { wa_dialog_outcome: "advance" }
  rescue OwnerIntelligence::ProfessionalDiscovery::Conflict, OwnerIntelligence::ProfessionalDiscovery::Invalid
    redirect_to inventory_destination(binding[:kind]), status: :see_other,
      alert: t("wa_profile_discovery.evidence.invalid")
  end

  def generate_discovery_opportunities
    binding = opportunity_binding
    return head :unprocessable_entity unless binding && params[:paid_consent] == "1"
    adapter = opportunity_adapter
    unless adapter.attempt_state(**binding) == "available"
      return redirect_to opportunity_destination(binding[:skill_ids]), status: :see_other,
        alert: t("wa_profile_discovery.commercial.unavailable")
    end
    adapter.generate!(**binding, paid_consent: true)
    redirect_to opportunity_destination(binding[:skill_ids]), status: :see_other, flash: { wa_dialog_outcome: "advance" }
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid, OwnerIntelligence::ProfessionalDiscovery::Conflict,
         OwnerIntelligence::AdaptiveOpportunityGeneration::Unavailable
    redirect_to opportunity_destination(binding[:skill_ids]), status: :see_other,
      alert: t("wa_profile_discovery.commercial.unavailable")
  end

  def review_discovery_opportunities
    binding = opportunity_binding
    return head :unprocessable_entity unless binding && params[:confirmation] == "1"
    raw = params[:decisions]
    return head :unprocessable_entity unless raw.nil? || raw.is_a?(ActionController::Parameters)
    decisions = raw ? raw.each_pair.to_h : {}
    return head :unprocessable_entity unless decisions.size <= GuidedDiscovery::CommercialReview::MAX_DECISIONS &&
      decisions.keys.all? { |id| id.match?(/\AOP-[0-9a-f]{64}\z/) } &&
      decisions.values.all? { |value| %w[accept reject].include?(value) }

    discovery_service.apply_adaptive_commercial_review!(source_digest: binding.fetch(:source_digest),
      base_revision: binding.fetch(:base_revision), kind: "services", selection: { "skill_ids" => binding.fetch(:skill_ids) },
      expected_digest: params[:expected_digest], decisions: decisions, confirmation: true)
    redirect_to opportunity_destination(binding[:skill_ids]), status: :see_other,
      notice: t("wa_profile_discovery.commercial.saved"), flash: { wa_dialog_outcome: "advance" }
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid, OwnerIntelligence::ProfessionalDiscovery::Conflict
    redirect_to opportunity_destination(binding[:skill_ids]), status: :see_other,
      alert: t("wa_profile_discovery.commercial.unavailable")
  end

  def declare_discovery_case
    source = params[:source_digest]
    version = discovery_base_revision
    submitted = params[:case_declaration]
    return head :unprocessable_entity unless source.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(source) &&
      version&.positive? && params[:confirmation] == "1" && params[:case_declaration_attested] == "1" &&
      submitted.is_a?(ActionController::Parameters)

    input = submitted.to_unsafe_h
    fields = ["label"] + GuidedDiscovery::CaseDeclaration::FIELDS
    return head :unprocessable_entity unless (input.keys - fields).empty? && input.values.all? { |value|
      value.is_a?(String) && value.valid_encoding? && value.bytesize <= GuidedDiscovery::CaseDeclaration::MAX_VALUE * 4
    }

    id = discovery_service.declare_adaptive_case!(source_digest: source, base_revision: version,
      input: input, confirmation: true)
    redirect_to owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq", case_detail_id: id),
      status: :see_other, notice: t("wa_profile_discovery.commercial.saved")
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid
    render_case_declaration_error(input, "case_declaration_invalid", :unprocessable_entity)
  rescue OwnerIntelligence::ProfessionalDiscovery::Conflict
    render_case_declaration_error(input, "source_conflict", :conflict)
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  def prepare_discovery_case_draft
    id = params[:case_id]
    source = params[:source_digest]
    version = discovery_base_revision
    return head :unprocessable_entity unless id.is_a?(String) && id.match?(/\AE-[0-9a-f]{64}\z/) &&
      source.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(source) && version&.positive? && params[:confirmation] == "1"

    destination = owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq", case_detail_id: id)
    discovery_service.prepare_adaptive_case_draft!(source_digest: source, base_revision: version, case_id: id, confirmation: true)
    redirect_to destination, status: :see_other, notice: t("wa_profile_discovery.commercial.saved")
  rescue ActiveRecord::RecordNotFound
    head :not_found
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid, OwnerIntelligence::ProfessionalDiscovery::Conflict
    redirect_to owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq"),
      status: :see_other, alert: t("wa_profile_discovery.portfolio_faq.source_conflict")
  end

  def save_discovery_case_associations
    id = params[:case_id]
    source = params[:source_digest]
    version = discovery_base_revision
    skills = params.fetch(:case_link_skill_ids, [])
    services = params.fetch(:case_link_service_ids, [])
    return head :unprocessable_entity unless id.is_a?(String) && GuidedDiscovery::CaseAssociations::ID.match?(id) &&
      source.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(source) && version&.positive? &&
      params[:confirmation] == "1" && params[:case_links_form] == "1" &&
      GuidedDiscovery::CaseAssociations.valid_ids?(skills) && GuidedDiscovery::CaseAssociations.valid_ids?(services)

    destination = owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq", case_detail_id: id)
    discovery_service.save_adaptive_case_associations!(source_digest: source, base_revision: version,
      case_id: id, skill_ids: skills, service_ids: services, confirmation: true)
    redirect_to destination, status: :see_other, notice: t("wa_profile_discovery.commercial.saved")
  rescue ActiveRecord::RecordNotFound
    head :not_found
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid
    redirect_to destination, status: :see_other, alert: t("wa_profile_discovery.portfolio_faq.case_links_invalid")
  rescue OwnerIntelligence::ProfessionalDiscovery::Conflict
    redirect_to owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq"),
      status: :see_other, alert: t("wa_profile_discovery.portfolio_faq.source_conflict")
  end

  def save_discovery_case_source_link
    id = params[:case_id]
    source = params[:source_digest]
    version = discovery_base_revision
    url = params[:case_source_url]
    return head :unprocessable_entity unless id.is_a?(String) && id.match?(/\AE-[0-9a-f]{64}\z/) &&
      source.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(source) &&
      version&.positive? && url.is_a?(String) && params[:confirmation] == "1"

    destination = owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq", case_detail_id: id)
    discovery_service.save_adaptive_case_source_link!(source_digest: source, base_revision: version,
      case_id: id, url: url, confirmation: true)
    redirect_to destination, status: :see_other, notice: t("wa_profile_discovery.commercial.saved")
  rescue ActiveRecord::RecordNotFound
    head :not_found
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid
    redirect_to destination, status: :see_other, alert: t("wa_profile_discovery.portfolio_faq.source_invalid")
  rescue OwnerIntelligence::ProfessionalDiscovery::Conflict
    redirect_to owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq"),
      status: :see_other, alert: t("wa_profile_discovery.portfolio_faq.source_conflict")
  end

  def save_discovery_case_artifact
    return head :not_found unless case_artifact_pilot?
    id = params[:case_id]
    source = params[:source_digest]
    version = discovery_base_revision
    action = params[:artifact_action]
    return head :unprocessable_entity unless id.is_a?(String) && id.match?(/\AE-[0-9a-f]{64}\z/) &&
      source.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(source) &&
      version&.positive? && %w[upload remove review revoke_review ai_grant revoke_ai_grant].include?(action) && params[:confirmation] == "1"

    destination = owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq", case_detail_id: id)
    if %w[ai_grant revoke_ai_grant].include?(action)
      attachment_id = params[:attachment_id]
      excerpt = params[:artifact_ai_excerpt]
      revoke = action == "revoke_ai_grant"
      return head :unprocessable_entity unless attachment_id.is_a?(String) && attachment_id.match?(/\A[1-9]\d{0,18}\z/) &&
        params[:artifact_file].nil? && (revoke ? excerpt.nil? : params[:artifact_ai_permission] == "1" && excerpt.is_a?(String))
      discovery_service.save_adaptive_case_ai_grant!(source_digest: source, base_revision: version,
        case_id: id, attachment_id: attachment_id.to_i, excerpt: excerpt, revoke: revoke, confirmation: true)
    elsif %w[review revoke_review].include?(action)
      attachment_id = params[:attachment_id]
      return head :unprocessable_entity unless attachment_id.is_a?(String) && attachment_id.match?(/\A[1-9]\d{0,18}\z/) &&
        params[:artifact_file].nil? && (action == "revoke_review" || params[:artifact_review_permission] == "1")
      discovery_service.review_adaptive_case_artifact!(source_digest: source, base_revision: version,
        case_id: id, attachment_id: attachment_id.to_i, revoke: action == "revoke_review", confirmation: true)
    else
      discovery_service.save_adaptive_case_artifact!(source_digest: source, base_revision: version,
        case_id: id, upload: params[:artifact_file], remove: action == "remove",
        permission: params[:artifact_permission] == "1", confirmation: true)
    end
    redirect_to destination, status: :see_other, notice: t("wa_profile_discovery.commercial.saved")
  rescue ActiveRecord::RecordNotFound
    head :not_found
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid
    redirect_to destination, status: :see_other, alert: t("wa_profile_discovery.portfolio_faq.artifact_invalid")
  rescue OwnerIntelligence::ProfessionalDiscovery::Conflict
    redirect_to owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq"),
      status: :see_other, alert: t("wa_profile_discovery.portfolio_faq.source_conflict")
  end

  def discovery_case_artifact_file
    return head :not_found unless case_artifact_pilot?
    id = params[:case_id]
    attachment_id = params[:attachment_id]
    return head :not_found unless id.is_a?(String) && id.match?(/\AE-[0-9a-f]{64}\z/) &&
      attachment_id.is_a?(String) && attachment_id.match?(/\A[1-9]\d{0,18}\z/)
    file = discovery_service.adaptive_case_artifact_download!(case_id: id, attachment_id: attachment_id.to_i)
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    send_data file.fetch(:bytes), type: "application/octet-stream", disposition: "attachment",
      filename: file.fetch(:filename)
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  def preview_discovery_case_artifact
    return head :not_found unless case_artifact_pilot?
    id = params[:case_id]
    attachment_id = params[:attachment_id]
    return head :not_found unless id.is_a?(String) && id.match?(/\AE-[0-9a-f]{64}\z/) &&
      attachment_id.is_a?(String) && attachment_id.match?(/\A[1-9]\d{0,18}\z/)
    file = discovery_service.adaptive_case_artifact_download!(case_id: id, attachment_id: attachment_id.to_i)
    content_type = file.fetch(:content_type)
    return head :not_found unless GuidedDiscovery::CaseArtifact::PREVIEW_TYPES.include?(content_type)

    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Content-Security-Policy"] = "default-src 'none'; sandbox"
    response.headers["Cross-Origin-Resource-Policy"] = "same-origin"
    send_data file.fetch(:bytes), type: content_type, disposition: "inline", filename: "portfolio-preview"
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  def generate_discovery_portfolio_faq
    binding = portfolio_faq_binding
    return head :unprocessable_entity unless binding && params[:paid_consent] == "1"
    adapter = portfolio_faq_adapter
    unless adapter.attempt_state(**binding) == "available"
      return redirect_to portfolio_faq_destination(binding), status: :see_other,
        alert: t("wa_profile_discovery.commercial.unavailable")
    end
    adapter.generate!(**binding, paid_consent: true)
    redirect_to portfolio_faq_destination(binding), status: :see_other, flash: { wa_dialog_outcome: "advance" }
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid, OwnerIntelligence::ProfessionalDiscovery::Conflict,
         OwnerIntelligence::AdaptiveOpportunityGeneration::Unavailable
    redirect_to portfolio_faq_destination(binding), status: :see_other,
      alert: t("wa_profile_discovery.commercial.unavailable")
  end

  def review_discovery_portfolio_faq
    binding = portfolio_faq_binding
    return head :unprocessable_entity unless binding && params[:confirmation] == "1"
    raw = params[:decisions]
    return head :unprocessable_entity unless raw.nil? || raw.is_a?(ActionController::Parameters)
    decisions = raw ? raw.each_pair.to_h : {}
    return head :unprocessable_entity unless decisions.size <= GuidedDiscovery::CommercialReview::MAX_DECISIONS &&
      decisions.keys.all? { |id| id.match?(/\A(?:PF|FAQ)-[0-9a-f]{64}\z/) } &&
      decisions.values.all? { |value| %w[accept reject].include?(value) }

    discovery_service.apply_adaptive_commercial_review!(source_digest: binding.fetch(:source_digest),
      base_revision: binding.fetch(:base_revision), kind: "portfolio_faq",
      selection: binding.slice(:case_ids, :service_ids, :policy_ids, :evidence_case_ids).stringify_keys,
      expected_digest: params[:expected_digest], decisions: decisions, confirmation: true)
    redirect_to portfolio_faq_destination(binding), status: :see_other,
      notice: t("wa_profile_discovery.commercial.saved"), flash: { wa_dialog_outcome: "advance" }
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid, OwnerIntelligence::ProfessionalDiscovery::Conflict
    redirect_to portfolio_faq_destination(binding), status: :see_other,
      alert: t("wa_profile_discovery.commercial.unavailable")
  end

  def replace_discovery_commercial_candidate
    binding = commercial_candidate_binding
    request = params[:review_request_digest]
    digest = params[:expected_replacement_digest]
    return head :unprocessable_entity unless binding && params[:confirmation] == "1" &&
      [request, digest].all? { |value| value.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(value) }

    discovery_service.replace_adaptive_commercial_candidate!(**binding, review_request_digest: request,
      expected_replacement_digest: digest, confirmation: true)
    redirect_to commercial_candidates_destination(candidate_id: binding.fetch(:candidate_id)), status: :see_other,
      notice: t("wa_profile_discovery.candidates.replaced"), flash: { wa_dialog_outcome: "advance" }
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid, OwnerIntelligence::ProfessionalDiscovery::Conflict
    redirect_to commercial_candidates_destination, status: :see_other,
      alert: t("wa_profile_discovery.commercial.unavailable")
  end

  def revoke_discovery_commercial_candidate
    binding = commercial_candidate_binding
    return head :unprocessable_entity unless binding && params[:confirmation] == "1"

    discovery_service.revoke_adaptive_commercial_candidate!(**binding, confirmation: true)
    redirect_to commercial_candidates_destination, status: :see_other,
      notice: t("wa_profile_discovery.candidates.revoked"), flash: { wa_dialog_outcome: "advance" }
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid, OwnerIntelligence::ProfessionalDiscovery::Conflict
    redirect_to commercial_candidates_destination, status: :see_other,
      alert: t("wa_profile_discovery.commercial.unavailable")
  end

  def cabinet
    @snapshot = @profile.approved_snapshot
    @answered_count = @profile.completed_sections
    @ai_spend = AiSpendLedger.spend_summary
    @version_count = @profile.professional_context_snapshots.count
    @open_intakes = ProjectIntake.submitted_for_owner.where(workspace_id: @workspace.id,
      status: %w[interviewing draft_spec]).count
    @upcoming_consultations = Consultation.where("start_time >= ?", Time.current).count
    @outgoing_count = @workspace.client_request_invitations.count
    @recent_outgoing = @workspace.client_request_invitations.order(created_at: :desc, id: :desc).limit(5)
  end

  def ai_activity
    @entries = @profile.ai_spend_entries.order(id: :desc).limit(30)
    @linked_invitation_by_entry_id = @workspace.client_request_invitations
      .where(owner_ai_entry_id: @entries.map(&:id))
      .index_by(&:owner_ai_entry_id)
    @spend = AiSpendLedger.spend_summary
  end

  private

  def render_case_declaration_error(input, key, status)
    @discovery_case_form_values = input
    @discovery_case_form_error = t("wa_profile_discovery.portfolio_faq.#{key}")
    # Rebuild the current authorized page; keep entered data in the private
    # response only, not in the URL/session or a second saved draft.
    params[:workflow] = "profile_discovery"
    params[:commercial] = "portfolio_faq"
    practice
    render :practice, status: status unless performed?
  end

  def discovery_service
    OwnerIntelligence::ProfessionalDiscovery.new(owner: current_user, profile: @profile)
  end

  def adaptive_discovery?(state)
    state.dig("plan", "version") == GuidedDiscovery::AdaptivePlan::VERSION
  end

  def discovery_generation(state)
    adapter = adaptive_discovery?(state) ? OwnerIntelligence::AdaptiveDiscoveryGeneration : OwnerIntelligence::DiscoveryGeneration
    adapter.new(owner: current_user, profile: @profile)
  end

  def discovery_extraction
    OwnerIntelligence::AdaptiveEvidenceExtraction.new(owner: current_user, profile: @profile)
  end

  # Preserve legacy one-answer links, while refusing ambiguous or forged
  # selections. The paid adapter still reconstructs the authorized packet.
  def evidence_selection
    single = params.key?(:evidence_question_id)
    batch = params.key?(:evidence_question_ids)
    return if single && batch
    ids = single ? [params[:evidence_question_id]] : params[:evidence_question_ids]
    return unless ids.is_a?(Array) && ids.size.between?(1, GuidedDiscovery::AdaptiveEvidenceContext::MAX_ANSWERS) &&
      ids.all? { |id| id.is_a?(String) && id.match?(/\AQ-[1-9][0-9]{0,8}\z/) } && ids.uniq == ids

    ids.sort
  end

  def evidence_binding
    explicit = params.key?(:evidence_question_id) || params.key?(:evidence_question_ids)
    revision = discovery_base_revision
    source = params[:source_digest]
    return unless revision&.positive? && source.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(source)
    ids = if explicit
      evidence_selection
    else
      discovery_service.eligible_adaptive_evidence_question_ids!(source_digest: source, base_revision: revision)
    end
    return unless ids.is_a?(Array) && ids.any?

    { source_digest: source, base_revision: revision, question_ids: ids }
  end

  def evidence_destination(binding)
    ids = binding.fetch(:question_ids)
    selection = ids.one? ? { evidence_question_id: ids.first } : { evidence_question_ids: ids }
    owner_practice_path(workflow: "profile_discovery", review: 1, **selection)
  end

  def load_adaptive_evidence
    explicit = params.key?(:evidence_question_id) || params.key?(:evidence_question_ids)
    if !explicit && (params[:question_id].present? || params[:inventory_kind].present? || params[:commercial].present?)
      @discovery_evidence_cards = nil
      @discovery_evidence_selected = []
      @discovery_evidence_state = nil
      return
    end
    @discovery_evidence_cards = @discovery_questions.select do |card|
      card["criterion_id"].present? && @discovery_answers.key?(card.fetch("id"))
    end
    ids = if explicit
      evidence_selection
    else
      discovery_service.eligible_adaptive_evidence_question_ids!(
        source_digest: @discovery.fetch("source_digest"), base_revision: @discovery.fetch("revision"))
    end
    unless ids.is_a?(Array) && ids.any?
      if explicit
        flash.now[:alert] = t("wa_profile_discovery.evidence.select_answers", count: GuidedDiscovery::AdaptiveEvidenceContext::MAX_ANSWERS)
      end
      @discovery_evidence_selected = []
      @discovery_evidence_state = @discovery_evidence_cards.any? ? "reviewed" : "no_eligible"
      return
    end

    cards = @discovery_evidence_cards.index_by { |card| card.fetch("id") }
    raise ActiveRecord::RecordNotFound unless ids.all? { |id| cards.key?(id) }
    @discovery_evidence_selected = ids.map { |id| cards.fetch(id) }
    binding = { source_digest: @discovery.fetch("source_digest"), base_revision: @discovery.fetch("revision"),
      question_ids: ids }
    adapter = discovery_extraction
    @discovery_evidence_state = adapter.attempt_state(**binding)
    if @discovery_evidence_state == "invalid_result"
      @discovery_evidence_failure = adapter.failure_metadata(**binding)
    end
    selected = params[:evidence_request_digest]
    if %w[recoverable recoverable_previous].include?(@discovery_evidence_state)
      @discovery_evidence_preview = adapter.recover!(**binding, recovery_request_digest: selected.presence)
    elsif @discovery_evidence_state == "reconciliation_required"
      @discovery_evidence_options = adapter.recovery_options!(**binding)
      @discovery_evidence_preview = adapter.recover!(**binding, recovery_request_digest: selected) if selected.present?
    end
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid, OwnerIntelligence::AdaptiveEvidenceExtraction::Unavailable
    flash.now[:alert] = t("wa_profile_discovery.evidence.invalid")
  end

  def inventory_question_ids(value)
    return unless value.is_a?(Array) && value.size.between?(1, GuidedDiscovery::EvidenceReview::MAX_REFS) &&
      value.all? { |id| id.is_a?(String) && id.match?(/\AQ-[1-9][0-9]{0,8}\z/) } &&
      value.uniq == value
    value.sort
  end

  def inventory_binding
    kind = params[:inventory_kind]
    revision = discovery_base_revision
    ids = params[:inventory_entity_ids]
    questions = inventory_question_ids(params[:inventory_question_ids])
    source = params[:source_digest]
    return unless GuidedDiscovery::Quality::INVENTORIES.value?(kind) && revision&.positive? &&
      source.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(source) &&
      ids.is_a?(Array) && ids.any? && ids.uniq == ids &&
      ids.all? { |id| id.is_a?(String) && id.match?(/\AE-[0-9a-f]{64}\z/) } && questions

    { source_digest: source, base_revision: revision, kind: kind, entity_ids: ids.sort, question_ids: questions }
  end

  def inventory_destination(kind)
    owner_practice_path(workflow: "profile_discovery", review: 1, inventory_kind: kind)
  end

  # This is a private, read-only selector. The service reconstructs and
  # validates the whole registry and every source at preview and apply.
  def load_adaptive_inventory
    entities = @discovery.dig("plan", "entities")
    @discovery_inventory_groups = GuidedDiscovery::Quality::INVENTORIES.filter_map do |field, kind|
      members = entities.select { |entity| entity.fetch("kind") == kind }
      next if members.empty?

      criterion = "#{GuidedDiscovery::Quality::ENTITY_FIELDS.fetch(kind).first}:#{field}"
      cards = @discovery_questions.select do |card|
        card["criterion_id"] == criterion && @discovery_answers.key?(card.fetch("id"))
      end
      check = @discovery_quality.fetch("checks").find { |row| row.fetch("id") == criterion }
      { kind: kind, members: members, cards: cards, confirmed: check&.fetch("status") == "satisfied" }
    end
    return unless params[:inventory_kind].present?

    raise ActiveRecord::RecordNotFound if params.key?(:evidence_question_id) || params.key?(:evidence_question_ids) || params[:evidence_select] == "1"
    @discovery_inventory_group = @discovery_inventory_groups.find { |group| group[:kind] == params[:inventory_kind] }
    raise ActiveRecord::RecordNotFound unless @discovery_inventory_group
    return unless params[:inventory_preview] == "1"

    @discovery_inventory_selected = inventory_question_ids(params[:inventory_question_ids])
    unless @discovery_inventory_selected
      flash.now[:alert] = t("wa_profile_discovery.inventory.select_sources", count: GuidedDiscovery::EvidenceReview::MAX_REFS)
      return
    end
    @discovery_inventory_preview = discovery_service.preview_adaptive_inventory!(
      source_digest: @discovery.fetch("source_digest"), base_revision: @discovery.fetch("revision"),
      kind: @discovery_inventory_group.fetch(:kind),
      entity_ids: @discovery_inventory_group.fetch(:members).map { |entity| entity.fetch("id") },
      question_ids: @discovery_inventory_selected)
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid
    flash.now[:alert] = t("wa_profile_discovery.evidence.invalid")
  end

  def discovery_base_revision
    raw = params[:base_revision]
    version = Integer(raw.to_s, 10, exception: false)
    version if version && version.between?(0, 1_000_000)
  end

  def load_discovery_history
    @discovery_history = true
    service = discovery_service
    if params.key?(:revision_id)
      id = Integer(params[:revision_id].to_s, 10, exception: false)
      raise ActiveRecord::RecordNotFound unless id && id.between?(1, 9_223_372_036_854_775_807)
      @historical_discovery = service.historical_revision!(id: id)
    else
      before = nil
      if params.key?(:before_version)
        before = Integer(params[:before_version].to_s, 10, exception: false)
        raise ActiveRecord::RecordNotFound unless before && before.between?(1, 2_147_483_647)
      end
      rows = service.history(before_version: before)
      @discovery_history_rows = rows.first(30)
      @discovery_history_next = @discovery_history_rows.last[1] if rows.size > 30
    end
  end

  def load_discovery(question_id: params[:question_id])
    service = discovery_service
    @discovery = service.read
    @discovery_adaptive = adaptive_discovery?(@discovery)
    if @discovery_adaptive
      binding = { source_digest: @discovery.fetch("source_digest"), base_revision: @discovery.fetch("revision") }
      if @discovery["state"] == "stale"
        @discovery_revalidation = service.preview_adaptive_revalidation!(**binding)
      else
        projection = service.adaptive_context!(**binding).fetch("projection")
        @discovery_quality = projection.fetch("quality")
        @discovery_planning = projection.fetch("planning")
        @discovery_next_target = @discovery_planning.fetch("targets").first
        if @discovery_next_target
          rubric = @discovery_next_target.fetch("rubric")
          criterion = @discovery_next_target.fetch("criterion_id")
          checks = @discovery_quality.fetch("checks").select { |check| check.fetch("rubric") == rubric }
          @discovery_next_target_page = checks.index { |check| check.fetch("id") == criterion } / DISCOVERY_QUALITY_PAGE_SIZE + 1
          parts = criterion.split(":")
          @discovery_next_target_entity = projection.fetch("entities").find { |entity| entity.fetch("id") == parts[2] } if parts.size == 4
        end
        @discovery_pending_reviews = projection.fetch("facts").count { |fact| fact.fetch("state") == "proposed" }
      end
    end
    @discovery_questions = @discovery.dig("plan", "questions") || []
    @discovery_answers = @discovery.dig("plan", "answers") || {}
    @discovery_summary = {
      answered: @discovery_answers.size,
      total: @discovery_questions.size,
      pending_reviews: @discovery_pending_reviews || 0
    }
    @discovery_locale = @discovery.dig("plan", "locale") || I18n.locale.to_s
    if params.key?(:case_detail_id) && params[:commercial] != "portfolio_faq"
      raise ActiveRecord::RecordNotFound
    end
    if %i[commercial skill_ids case_ids service_ids policy_ids commercial_select candidate_id commercial_page replacement_review replacement_page case_detail_id].any? { |key| params.key?(key) }
      raise ActiveRecord::RecordNotFound if (params.key?(:replacement_review) || params.key?(:replacement_page)) && params[:commercial] != "candidates"
      case params[:commercial]
      when "portfolio_faq" then load_portfolio_faq
      when "candidates" then load_commercial_candidates
      else load_opportunities
      end
      return
    end
    if params.key?(:quality_rubric) || params.key?(:quality_page)
      load_quality_drilldown
      return
    end
    @discovery_recoverable = false
    @discovery_generate_available = false
    @discovery_generation_status_key = "wa_profile_discovery.generation_blocked"
    if @discovery["state"] != "stale" && !@discovery.dig("progress", "next_question_id") &&
        !@discovery.dig("progress", "generation_complete")
      binding = { source_digest: @discovery.fetch("source_digest"),
        base_revision: @discovery.fetch("revision"), locale: @discovery_locale }
      generation = discovery_generation(@discovery)
      @discovery_recoverable = generation.recoverable?(**binding)
      @discovery_generate_available = !@discovery_recoverable && generation.available?(**binding)
      unless @discovery_generate_available || @discovery_recoverable
        @discovery_generation_status_key = if !OwnerIntelligence::Grok.enabled?
          "wa_profile_discovery.provider_off"
        elsif !OwnerIntelligence::DiscoveryGeneration.enabled?
          "wa_profile_discovery.paid_generation_off"
        else
          "wa_profile_discovery.generation_blocked"
        end
      end
    end
    return unless @discovery["state"] == "draft"
    if params[:review] == "1" && question_id.blank?
      if @discovery_adaptive
        load_adaptive_inventory
        load_adaptive_evidence unless @discovery_inventory_group
      end
      return
    end
    requested = question_id.presence || @discovery.dig("progress", "next_question_id")
    @discovery_question = @discovery_questions.find { |card| card.fetch("id") == requested }
  end

  def opportunity_adapter
    OwnerIntelligence::AdaptiveOpportunityGeneration.new(owner: current_user, profile: @profile)
  end

  def opportunity_ids
    ids = params[:skill_ids]
    return unless ids.is_a?(Array) && ids.size.between?(1, GuidedDiscovery::OpportunityContext::MAX_SKILLS) &&
      ids.uniq == ids && ids.all? { |id| id.is_a?(String) && id.match?(/\AE-[0-9a-f]{64}\z/) }

    ids.sort
  end

  def opportunity_binding
    ids = opportunity_ids
    source = params[:source_digest]
    revision = discovery_base_revision
    return unless ids && revision&.positive? && source.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(source)

    { source_digest: source, base_revision: revision, skill_ids: ids }
  end

  def opportunity_destination(ids = nil)
    owner_practice_path(workflow: "profile_discovery", commercial: "services", skill_ids: ids)
  end

  def load_opportunities
    raise ActiveRecord::RecordNotFound unless @discovery_quality && @discovery["state"] == "draft" && params[:commercial] == "services"
    raise ActiveRecord::RecordNotFound if %i[question_id review quality_rubric quality_page inventory_kind evidence_question_id evidence_question_ids evidence_select case_ids service_ids policy_ids candidate_id commercial_page].any? { |key| params.key?(key) }

    @discovery_commercial = "services"
    binding = { source_digest: @discovery.fetch("source_digest"), base_revision: @discovery.fetch("revision") }
    assortment = discovery_service.adaptive_assortment!(**binding)
    @discovery_opportunity_skills = assortment.fetch("skills").select do |skill|
      skill.fetch("source_state") == "current" && %w[direct conditional evaluate_first].include?(skill.fetch("mode")) &&
        GuidedDiscovery::OpportunityContext::REQUIRED_SKILL_FIELDS.all? do |field|
          skill.dig("facts", field, "status") == "satisfied" && %w[confirmed supported].include?(skill.dig("facts", field, "state"))
        end
    end
    return unless params.key?(:skill_ids) || params[:commercial_select] == "1"

    ids = opportunity_ids
    unless ids
      flash.now[:alert] = t("wa_profile_discovery.commercial.select", count: GuidedDiscovery::OpportunityContext::MAX_SKILLS)
      return
    end
    eligible = @discovery_opportunity_skills.index_by { |skill| skill.fetch("id") }
    raise ActiveRecord::RecordNotFound unless ids.all? { |id| eligible.key?(id) }
    @discovery_opportunity_selected = ids.map { |id| eligible.fetch(id) }
    args = binding.merge(skill_ids: ids)
    adapter = opportunity_adapter
    @discovery_opportunity_state = adapter.attempt_state(**args)
    if @discovery_opportunity_state == "recoverable"
      settled = adapter.recover_for_review!(**args)
      @discovery_opportunity_reviewed = @discovery.dig("plan", "commercial_reviews", settled.fetch("request_digest")).present?
      @discovery_opportunity_preview = settled.fetch("preview") unless @discovery_opportunity_reviewed
    end
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid, OwnerIntelligence::AdaptiveOpportunityGeneration::Unavailable
    @discovery_opportunity_state = "unavailable"
    flash.now[:alert] = t("wa_profile_discovery.commercial.unavailable")
  end

  def portfolio_faq_adapter
    OwnerIntelligence::AdaptivePortfolioFaqGeneration.new(owner: current_user, profile: @profile)
  end

  def portfolio_faq_selection
    return if params.key?(:skill_ids) || params.key?(:case_detail_id)
    scope = {}
    %i[case_ids service_ids policy_ids].each do |key|
      ids = params.fetch(key, [])
      max = key == :policy_ids ? GuidedDiscovery::PortfolioFaqContext::POLICY_IDS.size : GuidedDiscovery::PortfolioFaqContext::MAX_SELECTION
      return unless ids.is_a?(Array) && ids.size <= max && ids.uniq == ids
      return unless ids.all? do |id|
        id.is_a?(String) && (key == :policy_ids ? GuidedDiscovery::PortfolioFaqContext::POLICY_IDS.include?(id) : id.match?(/\AE-[0-9a-f]{64}\z/))
      end
      scope[key] = ids.sort
    end
    if params.key?(:evidence_case_ids)
      ids = params[:evidence_case_ids]
      return unless case_artifact_pilot? && ids.is_a?(Array) && ids.size == 1 &&
        scope.fetch(:case_ids).include?(ids.first) && scope.fetch(:service_ids).empty? && scope.fetch(:policy_ids).empty?
      scope[:evidence_case_ids] = ids
    end
    scope if scope.values.any?(&:any?)
  end

  def portfolio_faq_binding
    selection = portfolio_faq_selection
    source = params[:source_digest]
    revision = discovery_base_revision
    return unless selection && revision&.positive? && source.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(source)

    selection.merge(source_digest: source, base_revision: revision)
  end

  def portfolio_faq_destination(binding = nil)
    # HTML forms omit unselected groups; canonical links do the same.
    selection = binding ? binding.slice(:case_ids, :service_ids, :policy_ids, :evidence_case_ids).reject { |_key, ids| ids.empty? } : {}
    owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq", **selection)
  end

  def case_artifact_pilot?
    Rails.env.test? || (Rails.env.development? && request.local?)
  end

  def load_portfolio_faq
    raise ActiveRecord::RecordNotFound unless @discovery_quality && @discovery["state"] == "draft"
    raise ActiveRecord::RecordNotFound if %i[question_id review quality_rubric quality_page inventory_kind evidence_question_id evidence_question_ids evidence_select skill_ids candidate_id commercial_page].any? { |key| params.key?(key) }

    @discovery_commercial = "portfolio_faq"
    binding = { source_digest: @discovery.fetch("source_digest"), base_revision: @discovery.fetch("revision") }
    assortment = discovery_service.adaptive_assortment!(**binding)
    reviewed_fact = ->(fact) { fact.fetch("status") == "satisfied" && %w[confirmed supported excluded quote_only].include?(fact["state"]) }
    case_rows = assortment.fetch("cases")
    @discovery_pf_case_rows = case_rows.select { |row| row.fetch("source_state") == "current" }
    @discovery_pf_stale_case_count = case_rows.count { |row| row.fetch("source_state") != "current" }
    @discovery_pf_inventory = assortment.fetch("inventory").fetch("portfolio:case_inventory")
    # Restricted cases are visible to their owner, but not added to the existing
    # selectable AI set. The same current source/role checks still gate it.
    @discovery_pf_cases = @discovery_pf_case_rows.reject { |row| row.fetch("state") == "private_only" }
    portfolio_checks = @discovery_quality.fetch("checks").select { |check| check.fetch("rubric") == "portfolio" }
    @discovery_pf_case_pages = @discovery_pf_case_rows.to_h do |row|
      criterion = row.fetch("gaps").first || row.fetch("facts").values.first.fetch("criterion_id")
      index = portfolio_checks.index { |check| check.fetch("id") == criterion }
      [row.fetch("id"), index / DISCOVERY_QUALITY_PAGE_SIZE + 1]
    end
    @discovery_pf_services = assortment.fetch("services").select do |row|
      row.fetch("source_state") == "current" && !%w[excluded stale].include?(row.fetch("mode")) &&
        row.fetch("facts").slice(*GuidedDiscovery::PortfolioFaqContext::FAQ_FIELDS).values.any?(&reviewed_fact)
    end
    @discovery_pf_policy = assortment.fetch("policy").select { |_id, fact| reviewed_fact.call(fact) }
    if params.key?(:case_detail_id)
      id = params[:case_detail_id]
      raise ActiveRecord::RecordNotFound if %i[case_ids service_ids policy_ids evidence_case_ids commercial_select replacement_review replacement_page].any? { |key| params.key?(key) }
      raise ActiveRecord::RecordNotFound unless id.is_a?(String) && @discovery_pf_case_rows.any? { |row| row.fetch("id") == id }
      @discovery_pf_case_detail = discovery_service.adaptive_case_source_link!(**binding, case_id: id)
      @discovery_pf_case_associations = discovery_service.adaptive_case_associations!(**binding, case_id: id)
      @discovery_pf_case_row = @discovery_pf_case_rows.find { |row| row.fetch("id") == id }
      @discovery_pf_case_field_pages = portfolio_checks.each_with_index.filter_map do |check, index|
        [check.fetch("id"), index / DISCOVERY_QUALITY_PAGE_SIZE + 1] if check.fetch("id").start_with?("portfolio:case:#{id}:")
      end.to_h
      if case_artifact_pilot?
        @discovery_pf_case_artifact = discovery_service.adaptive_case_artifact!(**binding, case_id: id)
      end
      return
    end
    return unless %i[case_ids service_ids policy_ids evidence_case_ids].any? { |key| params.key?(key) } || params[:commercial_select] == "1"

    selection = portfolio_faq_selection
    unless selection
      flash.now[:alert] = t("wa_profile_discovery.portfolio_faq.select", count: GuidedDiscovery::PortfolioFaqContext::MAX_SELECTION)
      return
    end
    cases = @discovery_pf_cases.index_by { |row| row.fetch("id") }
    services = @discovery_pf_services.index_by { |row| row.fetch("id") }
    raise ActiveRecord::RecordNotFound unless selection.fetch(:case_ids).all? { |id| cases.key?(id) } &&
      selection.fetch(:service_ids).all? { |id| services.key?(id) } &&
      selection.fetch(:policy_ids).all? { |id| @discovery_pf_policy.key?(id) }

    @discovery_pf_selection = selection
    @discovery_pf_selected_cases = selection.fetch(:case_ids).map { |id| cases.fetch(id) }
    @discovery_pf_selected_services = selection.fetch(:service_ids).map { |id| services.fetch(id) }
    if selection.key?(:evidence_case_ids)
      @discovery_pf_excerpt = discovery_service.adaptive_case_artifact!(**binding,
        case_id: selection.fetch(:evidence_case_ids).sole)["ai_excerpt"]
      raise OwnerIntelligence::ProfessionalDiscovery::Invalid unless @discovery_pf_excerpt
    end
    args = binding.merge(selection)
    adapter = portfolio_faq_adapter
    @discovery_pf_state = adapter.attempt_state(**args)
    if @discovery_pf_state == "recoverable"
      settled = adapter.recover_for_review!(**args)
      @discovery_pf_reviewed = @discovery.dig("plan", "commercial_reviews", settled.fetch("request_digest")).present?
      @discovery_pf_preview = settled.fetch("preview") unless @discovery_pf_reviewed
    end
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid, OwnerIntelligence::AdaptiveOpportunityGeneration::Unavailable
    @discovery_pf_state = "unavailable"
    flash.now[:alert] = t("wa_profile_discovery.commercial.unavailable")
  end

  def commercial_candidate_id?(id)
    id.is_a?(String) && id.match?(/\A(?:OP|PF|FAQ)-[0-9a-f]{64}\z/)
  end

  def commercial_candidate_binding
    id = params[:candidate_id]
    source = params[:source_digest]
    digest = params[:expected_candidate_digest]
    revision = discovery_base_revision
    return unless commercial_candidate_id?(id) && revision&.positive? &&
      [source, digest].all? { |value| value.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(value) }

    { source_digest: source, base_revision: revision, candidate_id: id, expected_candidate_digest: digest }
  end

  def commercial_candidates_destination(**selection)
    owner_practice_path(workflow: "profile_discovery", commercial: "candidates", **selection)
  end

  # Render only revalidated candidate content, never a stale stored claim.
  # Small pages bound the handoff payload, not the size of the registry.
  def load_commercial_candidates
    raise ActiveRecord::RecordNotFound unless @discovery_quality && @discovery["state"] == "draft"
    raise ActiveRecord::RecordNotFound if %i[question_id review quality_rubric quality_page inventory_kind evidence_question_id evidence_question_ids evidence_select skill_ids case_ids service_ids policy_ids commercial_select].any? { |key| params.key?(key) }

    @discovery_commercial = "candidates"
    plan = @discovery.fetch("plan")
    registry = plan.fetch("commercial_candidates", {})
    @discovery_candidate_revoked_count = plan.fetch("commercial_candidate_revocations", {}).size
    @discovery_candidate_count = registry.size
    binding = { source_digest: @discovery.fetch("source_digest"), base_revision: @discovery.fetch("revision") }
    if params.key?(:candidate_id)
      id = params[:candidate_id]
      raise ActiveRecord::RecordNotFound unless commercial_candidate_id?(id) && registry.key?(id) && !params.key?(:commercial_page)
      @discovery_candidate_detail = discovery_service.adaptive_commercial_handoff!(**binding, candidate_ids: [id]).fetch("candidates").sole
      load_commercial_replacements(plan, binding, id)
    else
      raise ActiveRecord::RecordNotFound if params.key?(:replacement_review) || params.key?(:replacement_page)
      raw = params.fetch(:commercial_page, "1")
      raise ActiveRecord::RecordNotFound unless raw.is_a?(String) && raw.match?(/\A[1-9][0-9]{0,8}\z/)
      @discovery_candidate_page = raw.to_i
      page_size = 3
      @discovery_candidate_pages = [(registry.size + page_size - 1) / page_size, 1].max
      raise ActiveRecord::RecordNotFound if @discovery_candidate_page > @discovery_candidate_pages
      ids = registry.keys.sort.slice((@discovery_candidate_page - 1) * page_size, page_size)
      @discovery_candidate_rows = ids.empty? ? [] : discovery_service.adaptive_commercial_handoff!(**binding, candidate_ids: ids).fetch("candidates")
    end
  rescue OwnerIntelligence::ProfessionalDiscovery::Invalid
    @discovery_candidate_unavailable = true
    flash.now[:alert] = t("wa_profile_discovery.commercial.unavailable")
  end

  # Index only exact owner-reviewed replacement metadata. Revalidate the
  # selected result before displaying any content; no provider call on GET.
  def load_commercial_replacements(plan, binding, id)
    retained = plan.fetch("commercial_candidates").fetch(id)
    reviews = plan.fetch("commercial_reviews", {}).filter_map do |request, review|
      decision = review.fetch("decisions", {})[id]
      next unless review["actor_id"] == current_user.id && review["source_digest"] == binding.fetch(:source_digest) &&
        review["version"] == GuidedDiscovery::CommercialReview::VERSION &&
        GuidedDiscovery::CommercialReview::KINDS.fetch(review["operation"], []).include?(retained.fetch("group")) &&
        decision && decision.values_at("decision", "outcome") == ["accept", "existing_preserved"] &&
        decision["candidate_digest"] != retained.fetch("candidate_digest")

      { "request" => request, "revision" => review.fetch("base_revision") }
    end.sort_by { |item| [-item.fetch("revision"), item.fetch("request")] }
    if params.key?(:replacement_review)
      request = params[:replacement_review]
      raise ActiveRecord::RecordNotFound unless !params.key?(:replacement_page) && request.is_a?(String) &&
        GuidedDiscovery::Quality::SHA.match?(request) && reviews.any? { |item| item.fetch("request") == request }
      @discovery_candidate_replacement = discovery_service.preview_adaptive_commercial_replacement!(
        **binding, candidate_id: id, review_request_digest: request)
    else
      raw = params.fetch(:replacement_page, "1")
      raise ActiveRecord::RecordNotFound unless raw.is_a?(String) && raw.match?(/\A[1-9][0-9]{0,8}\z/)
      @discovery_replacement_page = raw.to_i
      @discovery_replacement_pages = [(reviews.size + 2) / 3, 1].max
      raise ActiveRecord::RecordNotFound if @discovery_replacement_page > @discovery_replacement_pages
      @discovery_replacement_rows = reviews.slice((@discovery_replacement_page - 1) * 3, 3)
    end
  end

  # Free, current owner-only quality view. Pagination does not cap discovery.
  def load_quality_drilldown
    rubric = params[:quality_rubric]
    raise ActiveRecord::RecordNotFound unless @discovery_quality && rubric.is_a?(String) &&
      @discovery_quality.fetch("rubrics").key?(rubric)
    raise ActiveRecord::RecordNotFound if %i[question_id review inventory_kind evidence_question_id evidence_question_ids evidence_select].any? { |key| params.key?(key) }

    checks = @discovery_quality.fetch("checks").select { |check| check.fetch("rubric") == rubric }
    page = params.fetch(:quality_page, "1")
    raise ActiveRecord::RecordNotFound unless page.is_a?(String) && page.match?(/\A[1-9][0-9]{0,8}\z/)
    page = page.to_i
    page_size = DISCOVERY_QUALITY_PAGE_SIZE
    pages = [(checks.size + page_size - 1) / page_size, 1].max
    raise ActiveRecord::RecordNotFound if page > pages
    @discovery_quality_rubric = rubric
    @discovery_quality_page = page
    @discovery_quality_pages = pages
    @discovery_quality_checks = checks.slice((page - 1) * page_size, page_size)
    @discovery_quality_entities = @discovery.dig("plan", "entities").index_by { |entity| entity.fetch("id") }
    @discovery_quality_questions = @discovery_questions.group_by { |card| card["criterion_id"] }
    @discovery_quality_cards = @discovery_questions.index_by { |card| card.fetch("id") }
    @discovery_quality_evidence_tasks = {}
    if rubric == "portfolio" && @discovery["state"] == "draft" && case_artifact_pilot?
      criterion_ids = @discovery_quality_checks.filter_map do |check|
        check.fetch("id") if check.fetch("field") == "evidence" &&
          %w[missing unsupported stale].include?(check.fetch("status")) && check.fetch("id").start_with?("portfolio:case:")
      end
      if criterion_ids.any?
        @discovery_quality_evidence_tasks = discovery_service.adaptive_case_evidence_tasks!(
          source_digest: @discovery.fetch("source_digest"), base_revision: @discovery.fetch("revision"),
          criterion_ids: criterion_ids)
      end
    end
  end

  def render_invalid_answer(key, choices, notes, unsure, message)
    @answers = @profile.owner_interview_answers.reload.index_by(&:section_key)
    @current_key = key
    @question = OwnerIntelligence::Catalog.question(key)
    @answer = OwnerInterviewAnswer.new(
      section_key: key, selected_options: choices & @question.fetch(:options).keys,
      notes: notes, unsure: unsure
    )
    @answer_invalid = true
    flash.now[:alert] = t(message)
    render :show, status: :unprocessable_entity
  end

  def require_owner!
    redirect_to sign_in_path, alert: t("owner_setup.owner_only") unless owner_signed_in?
  end

  def set_professional_profile
    @workspace = current_user.owner_workspace || current_user.create_owner_workspace!
    @profile = @workspace.professional_profile || @workspace.create_professional_profile!
  end
end
