# Private artifact catalogue, backed by existing persisted source records.
# No duplicated documents, no speculative AI enrichment, no public files.
class OwnerArtifactsController < ApplicationController
  before_action :require_owner!

  def index
    @library_kinds = %w[all invitation ai requirements conversation service]
    if ClientRequestPilot.enabled?(request: request)
      @library_kinds.insert(1, "invitation_draft")
      @saved_task_revision = Activity::SavedTaskRevision.for(workspace: workspace)
    end
    profile = workspace.professional_profile
    discovery_rows = profile&.professional_discovery_revisions
      &.where(author_id: current_user.id)&.order(version: :desc)&.limit(30)&.pluck(:id, :version, :created_at) || []
    @library_kinds << "profile_discovery" if discovery_rows.any? || params[:kind] == "profile_discovery"
    @library_kinds << "portfolio_case"
    case_rows = current_case_records(profile)
    @kind = @library_kinds.include?(params[:kind]) ? params[:kind] : "all"
    @query = params[:q].to_s.strip.slice(0, 120)
    @artifacts = collection
    @artifacts = @artifacts.sort_by { |item| [item[:created_at], item[:id]] }.reverse.first(100)
    if @library_kinds.include?("invitation_draft")
      # Independent bounded slice: older drafts must not be crowded out by AI artifacts.
      workspace.invitation_draft_sessions.order(updated_at: :desc, id: :desc).limit(100).each do |draft|
        @artifacts << { kind: "invitation_draft", id: draft.id, draft: draft,
          title: draft.display_title, created_at: draft.created_at, sort_at: draft.updated_at }
      end
      @artifacts = @artifacts.sort_by { |item| [item[:sort_at] || item[:created_at], item[:id], item[:kind]] }.reverse
    end
    # Independent bounded metadata slice. No payload, source digest or
    # private notes in library HTML/search attributes or artifact exports.
    discovery_rows.each do |id, version, created_at|
      @artifacts << { kind: "profile_discovery", id: id, version: version, created_at: created_at,
        title: t("activity_journal.discovery_revision", version: version),
        path: owner_practice_path(workflow: "profile_discovery", revision_id: id) }
    end
    case_rows.each do |item|
      @artifacts << { kind: "portfolio_case", id: item.fetch("revision_id"), case_id: item.fetch("id"),
        title: item.fetch("label"), version: item.fetch("revision"), created_at: item.fetch("revision_at"),
        path: owner_practice_path(workflow: "profile_discovery", commercial: "portfolio_faq", case_detail_id: item.fetch("id")) }
    end
    @artifacts.sort_by! { |item| [item[:sort_at] || item[:created_at], item[:id], item[:kind], item[:case_id].to_s] }.reverse!
    @kind_counts = @artifacts.group_by { |item| item[:kind] }.transform_values(&:size)
    @latest_at = @artifacts.map { |item| item[:sort_at] || item[:created_at] }.max
    response.headers["Cache-Control"] = "private, no-store"
  end

  def export
    kind = params[:kind].to_s
    id = params[:id].to_s
    return head :not_found unless id.match?(/\A[1-9]\d*\z/)

    payload = case kind
    when "invitation"
      invitation = workspace.client_request_invitations.find_by(id: id)
      return head :not_found unless invitation
      approved_document = invitation.document_bound? ? invitation.approved_document_for_owner!(current_user) : invitation.approved_client_preview
      { type: "invitation", id: invitation.id, created_at: invitation.created_at.iso8601,
        title: invitation.seed_title, status: invitation.state.to_s, author: current_user.email,
        source: "owner invitation", content: {
          project_type: invitation.seed_project_type, goal: invitation.seed_goal,
          approved_client_preview: approved_document,
          document_number: invitation.invitation_draft_revision&.number,
          client_digest: invitation.approved_document_digest,
          brief_selections: invitation.brief_selections, brief_decisions: invitation.brief_decisions,
          brief_notes: invitation.brief_notes,
          linked_intake_id: (invitation.project_intake_id if invitation.submitted_at.present?),
          ai_entry_id: invitation.owner_ai_entry_id } }
    when "ai"
      entry = owner_ai_entries.find_by(id: id)
      return head :not_found unless entry
      { type: "ai", id: entry.id, created_at: entry.created_at.iso8601,
        title: entry.result.is_a?(Hash) ? entry.result["heading"].presence || entry.operation : entry.operation,
        status: entry.status, author: current_user.email, source: entry.model,
        operation: entry.operation, charged_usd: entry.charged_ticks && format("%.8f", entry.charged_ticks.to_f / AiSpendLedger::USD_TICKS),
        content: entry.result }
    when "conversation"
      conversation = workspace.owner_ai_conversations.includes(:owner_ai_messages).find_by(id: id)
      return head :not_found unless conversation
      { type: "conversation", id: conversation.id, created_at: conversation.created_at.iso8601,
        title: conversation.title, status: conversation.state, author: current_user.email,
        source: "owner AI workspace",
        content: conversation.owner_ai_messages.in_order.map { |msg|
          { id: msg.id, role: msg.role, state: msg.state, sequence: msg.sequence,
            occurred_at: msg.created_at.iso8601, body: msg.body, operation: msg.operation,
            ai_spend_entry_id: msg.ai_spend_entry_id,
            attachments: msg.files_attachments.includes(:blob).map { |attachment|
              { id: attachment.id, filename: attachment.blob.filename.to_s,
                content_type: attachment.blob.content_type, byte_size: attachment.blob.byte_size }
            } }
        } }
    when "service"
      version = ServiceOfferingVersion.joins(:service_offering)
        .where(service_offerings: { workspace_id: workspace.id }).find_by(id: id)
      return head :not_found unless version
      { type: "service", id: version.id, created_at: version.created_at.iso8601,
        title: version.title, status: version.approved? ? "approved" : "draft",
        author: current_user.email, source: "service offering #{version.service_offering_id}",
        version: version.version, digest: version.digest, content: version.canonical_data }
    when "requirements"
      set = IntakeRequirementSet.joins(:project_intake).where(project_intake_id: ProjectIntake.submitted_for_owner.select(:id))
        .where(project_intakes: { workspace_id: workspace.id }).find_by(id: id)
      return head :not_found unless set
      return head :conflict if set.contextual? && !set.contextual_source_current?
      { type: "requirements", id: set.id, created_at: set.created_at.iso8601,
        title: set.project_intake.title, status: "draft_revision", author: current_user.email,
        source: set.contextual? ? "submitted invitation #{set.client_request_invitation_id}" : "client scope revision #{set.intake_scope_revision_id}",
        version: set.version, project_intake_id: set.project_intake_id, content: set.requirements }
    else
      return head :not_found
    end

    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    send_data JSON.pretty_generate(payload), type: "text/plain; charset=utf-8",
      disposition: "attachment", filename: "rails-calendar-#{kind}-#{id}.txt"
  rescue InvitationDraftRevision::IntegrityError
    head :conflict
  end

  private

  def require_owner!
    return if owner_signed_in? && current_user.owner_workspace
    head :not_found
  end

  def workspace
    current_user.owner_workspace
  end

  def current_case_records(profile)
    return [] unless profile

    OwnerIntelligence::ProfessionalDiscovery.new(owner: current_user, profile: profile).current_case_library_records
  rescue OwnerIntelligence::ProfessionalDiscovery::Conflict, OwnerIntelligence::ProfessionalDiscovery::Invalid
    # Do not expose labels from an unverifiable revision; other source
    # records and the separate immutable history remain available.
    @case_library_unavailable = true
    []
  end

  def owner_ai_entries
    profile_id = workspace.professional_profile&.id
    own_intakes = ProjectIntake.submitted_for_owner.where(workspace_id: workspace.id).select(:id)
    owner_profile_entries = profile_id ? AiSpendEntry.where(professional_profile_id: profile_id, project_intake_id: nil) : AiSpendEntry.none
    owner_profile_entries.or(AiSpendEntry.where(project_intake_id: own_intakes, professional_profile_id: nil))
  end

  def collection
    records = []
    workspace.client_request_invitations.includes(:project_intake).order(id: :desc).limit(100).each do |item|
      preview = item.seed_goal
      if item.document_bound?
        begin
          preview = item.approved_document_for_owner!(current_user)
        rescue InvitationDraftRevision::IntegrityError
          # Preserve the receipt link; the detail/export fail closed.
          preview = ""
        end
      end
      records << { kind: "invitation", id: item.id, title: item.seed_title,
        summary: preview.truncate(260), source: "owner invitation", status: item.state.to_s,
        created_at: item.created_at, path: owner_invitation_path(item), preview: preview,
        composer_draft_id: item.document_bound? ? item.invitation_draft_revision.invitation_draft_session_id : nil }
    end
    owner_ai_entries.order(id: :desc).limit(100).each do |entry|
        result = entry.result.is_a?(Hash) ? entry.result : {}
        records << { kind: "ai", id: entry.id, title: result["heading"].presence || entry.operation,
          summary: result["draft"].to_s.truncate(260), source: entry.model, status: entry.status,
          created_at: entry.created_at,
          path: Activity::SourceLinks.ai_conversation_path(workspace_id: workspace.id, spend_entry: entry) ||
            (entry.operation == OwnerAi::Composer::VERSION && entry.status == "settled" ?
              owner_ai_assistant_path(entry_id: entry.id) : owner_ai_activity_path),
          preview: JSON.pretty_generate(result) }
    end
    IntakeRequirementSet.joins(:project_intake).where(project_intake_id: ProjectIntake.submitted_for_owner.select(:id))
      .where(project_intakes: { workspace_id: workspace.id })
      .includes(:project_intake).order(id: :desc).limit(100).each do |set|
      records << { kind: "requirements", id: set.id,
        title: "#{set.project_intake.title} · v#{set.version}",
        summary: "#{set.requirements.size} requirements", source: "intake #{set.project_intake_id}",
        status: "revision", created_at: set.created_at,
        path: owner_requirements_path(set.project_intake_id),
        preview: set.contextual? && !set.contextual_source_current? ? "" : JSON.pretty_generate(set.requirements) }
    end
    workspace.owner_ai_conversations.includes(:owner_ai_messages).order(id: :desc).limit(100).each do |conversation|
      messages = conversation.owner_ai_messages.sort_by(&:sequence)
      latest = messages.reverse.find { |message| message.role == "assistant" && message.state == "settled" }
      records << { kind: "conversation", id: conversation.id, title: conversation.title,
        summary: latest ? latest.body.truncate(260) : "#{messages.length} messages",
        source: "owner AI conversation", status: conversation.state, created_at: conversation.created_at,
        path: owner_ai_conversation_path(conversation),
        preview: latest ? latest.body : "#{messages.length} messages; open the private conversation to view the complete transcript." }
    end
    ServiceOfferingVersion.joins(:service_offering)
      .where(service_offerings: { workspace_id: workspace.id })
      .includes(:service_offering).order(id: :desc).limit(100).each do |version|
      records << { kind: "service", id: version.id,
        title: "#{version.title} · v#{version.version}",
        summary: version.summary, source: "service offering #{version.service_offering_id}",
        status: version.approved? ? "approved" : "draft", created_at: version.created_at,
        path: owner_service_path(version.service_offering_id),
        preview: JSON.pretty_generate(version.canonical_data) }
    end
    records
  end
end
