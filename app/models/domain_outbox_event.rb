# C2.3b: private transactionally-enqueued delivery record.
# The outbox holds identifiers only, not AI prompts, client answers or files.
# Source models and their immutable revisions remain authoritative.
class DomainOutboxEvent < ApplicationRecord
  belongs_to :workspace

  STATES = %w[pending delivered failed].freeze
  SOURCES = {
    "IntakeRequirementSet" => "requirements_saved",
    "OwnerAiMessage" => "ai_reply_saved",
    "ClientRequestInvitation" => %w[
      invitation_issued invitation_claimed invitation_submitted invitation_revoked
    ].freeze,
    "ServiceOfferingPublication" => %w[service_published service_unpublished].freeze,
    "ProjectIntake" => "intake_created",
    "IntakeScopeRevision" => "scope_revision_saved",
    "ProfessionalDiscoveryRevision" => "profile_discovery_saved"
  }.freeze
  MAX_ATTEMPTS = 5

  validates :source_type, inclusion: { in: SOURCES.keys }
  validates :kind, presence: true
  validates :state, inclusion: { in: STATES }
  validates :source_id, :source_version,
    numericality: { only_integer: true, greater_than: 0 }
  validates :attempts, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :occurred_at, presence: true
  validates :source_version, uniqueness: {
    scope: %i[workspace_id source_type source_id kind]
  }
  validate :allowed_kind

  # Owner-facing diagnostics must not disclose a client's unsent drafts.
  # Replay continues to use the full queue; only observable metrics are scoped.
  scope :visible_for_owner, -> {
    private_intakes = ClientRequestInvitation.where(submitted_at: nil)
      .where.not(project_intake_id: nil).select(:project_intake_id)
    where.not(source_type: "ProjectIntake", source_id: private_intakes)
      .where.not(source_type: "IntakeScopeRevision",
        source_id: IntakeScopeRevision.where(project_intake_id: private_intakes).select(:id))
      .where.not(source_type: "IntakeRequirementSet",
        source_id: IntakeRequirementSet.where(project_intake_id: private_intakes).select(:id))
  }

  scope :due, ->(now = Time.current) {
    where(state: %w[pending failed]).where("attempts < ?", MAX_ATTEMPTS)
      .where("next_attempt_at IS NULL OR next_attempt_at <= ?", now)
      .order(:id)
  }

  # Called synchronously by IntakeRequirementSet#after_create, inside the
  # same DB transaction as that immutable revision. No external delivery.
  def self.enqueue_requirement_revision!(revision)
    workspace_id = revision.project_intake&.workspace_id
    return unless workspace_id.present? && revision.persisted?

    now = Time.current
    insert_all([{
      workspace_id: workspace_id,
      source_type: "IntakeRequirementSet", source_id: revision.id,
      source_version: revision.version, kind: "requirements_saved",
      occurred_at: revision.created_at, state: "pending", attempts: 0,
      created_at: now, updated_at: now
    }], unique_by: :idx_domain_outbox_source_revision)
  end

  # Enqueue only an actual persisted, settled assistant reply in the same
  # transaction as the status transition. Never queue a pending or uncertain
  # provider attempt. No answer body or client information is copied.
  def self.enqueue_settled_reply!(message)
    return unless message.persisted? && message.role == "assistant" &&
      message.state == "settled" && message.ai_spend_entry&.status == "settled"
    workspace_id = message.owner_ai_conversation&.workspace_id
    return unless workspace_id.present? &&
      message.ai_spend_entry.professional_profile&.workspace_id == workspace_id

    now = Time.current
    insert_all([{
      workspace_id: workspace_id, source_type: "OwnerAiMessage",
      source_id: message.id, source_version: message.sequence,
      kind: "ai_reply_saved", occurred_at: message.updated_at || now,
      state: "pending", attempts: 0, created_at: now, updated_at: now
    }], unique_by: :idx_domain_outbox_source_revision)
  end

  # Reuse each existing invitation transition as an immutable source event.
  # No token_digest, client answers, invitation URLs or free-text data are queued.
  INVITATION_EVENT_FIELDS = {
    "invitation_issued" => [1, :created_at],
    "invitation_claimed" => [2, :claimed_at],
    "invitation_submitted" => [3, :submitted_at],
    "invitation_revoked" => [4, :revoked_at]
  }.freeze

  def self.enqueue_invitation_transition!(invitation, kind:)
    mapping = INVITATION_EVENT_FIELDS[kind]
    return unless mapping && invitation.persisted? &&
      invitation.workspace_id.present?

    version, timestamp_field = mapping
    occurred_at = invitation.public_send(timestamp_field)
    return unless occurred_at.present?

    now = Time.current
    insert_all([{
      workspace_id: invitation.workspace_id, source_type: "ClientRequestInvitation",
      source_id: invitation.id, source_version: version, kind: kind,
      occurred_at: occurred_at, state: "pending", attempts: 0,
      created_at: now, updated_at: now
    }], unique_by: :idx_domain_outbox_source_revision)
  end

  # Immutable publication audits, not an approval action or a mutable
  # published_version_id pointer, are authoritative for this event.
  # Each audit source is its own v1 immutable event, including unpublish.
  def self.enqueue_service_publication!(publication)
    return unless publication.persisted?
    offering = publication.service_offering
    return unless offering&.workspace_id.present? &&
      publication.owner_user_id == offering.workspace.owner_user_id
    kind = case publication.event
    when "publish"
      return unless publication.service_offering_version&.approved? &&
        publication.service_offering_version.service_offering_id == offering.id
      "service_published"
    when "unpublish"
      return if publication.service_offering_version_id.present?
      "service_unpublished"
    end
    return unless kind

    now = Time.current
    insert_all([{
      workspace_id: offering.workspace_id,
      source_type: "ServiceOfferingPublication", source_id: publication.id,
      source_version: 1, kind: kind, occurred_at: publication.created_at,
      state: "pending", attempts: 0, created_at: now, updated_at: now
    }], unique_by: :idx_domain_outbox_source_revision)
  end

  # The incoming intake is a source record, not a public notification.
  # Do not enqueue unassigned legacy/demo intakes with workspace_id=NULL.
  def self.enqueue_intake_created!(intake)
    return unless intake.persisted? && intake.workspace_id.present?
    now = Time.current
    insert_all([{
      workspace_id: intake.workspace_id, source_type: "ProjectIntake",
      source_id: intake.id, source_version: 1, kind: "intake_created",
      occurred_at: intake.created_at, state: "pending", attempts: 0,
      created_at: now, updated_at: now
    }], unique_by: :idx_domain_outbox_source_revision)
  end

  # Append-only 12-section snapshot, with author_role but no answer body.
  # Owner and client revisions remain private inside the owner workspace.
  def self.enqueue_scope_revision!(revision)
    intake = revision.project_intake
    return unless revision.persisted? && intake&.workspace_id.present?
    return unless revision.author_role.in?(%w[client owner])
    now = Time.current
    insert_all([{
      workspace_id: intake.workspace_id, source_type: "IntakeScopeRevision",
      source_id: revision.id, source_version: revision.version,
      kind: "scope_revision_saved", occurred_at: revision.created_at,
      state: "pending", attempts: 0, created_at: now, updated_at: now
    }], unique_by: :idx_domain_outbox_source_revision)
  end

  # Called inside the canonical immutable revision transaction. No payload
  # or provider result is copied into the envelope.
  def self.enqueue_professional_discovery!(revision)
    workspace = revision.professional_profile.workspace
    unless revision.persisted? && workspace&.persisted? &&
        revision.author_id == workspace.owner_user_id && revision.author.role == "owner" &&
        revision.digest == revision.expected_digest && connection.transaction_open?
      raise ArgumentError, "Discovery revision must belong to its owner transaction"
    end
    now = Time.current
    insert_all([{
      workspace_id: workspace.id, source_type: "ProfessionalDiscoveryRevision",
      source_id: revision.id, source_version: revision.version, kind: "profile_discovery_saved",
      occurred_at: revision.created_at, state: "pending", attempts: 0,
      created_at: now, updated_at: now
    }], unique_by: :idx_domain_outbox_source_revision)
  end

  private

  def allowed_kind
    errors.add(:kind, "is unsupported") unless Array(SOURCES[source_type]).include?(kind)
  end
end
