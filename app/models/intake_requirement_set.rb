# Private, append-only candidate requirements; NOT an approved specification.
# Requirement IDs remain stable for the same source section across revisions.
class IntakeRequirementSet < ApplicationRecord
  belongs_to :project_intake
  belongs_to :intake_scope_revision, optional: true
  belongs_to :client_request_invitation, optional: true

  validates :version, numericality: { only_integer: true, greater_than: 0 },
    uniqueness: { scope: :project_intake_id }
  validate :requirements_integrity

  def readonly?
    persisted?
  end

  # Transactional enqueue: a saved immutable revision cannot commit without
  # a durable replayable source reference. The legacy immediate projection is
  # retained during staged rollout; replay uses the same idempotent event key.
  after_create :enqueue_requirement_revision
  after_create_commit :record_requirement_revision

  def enqueue_requirement_revision
    DomainOutboxEvent.enqueue_requirement_revision!(self)
  end

  def record_requirement_revision
    Activity::Recorder.record!(workspace: project_intake.workspace, subject: self,
      kind: "requirements_saved", title: "#{project_intake.title} · v#{version}",
      metadata: { "version" => version }, occurred_at: created_at)
  end

  def contextual?
    client_request_invitation_id.present?
  end

  # Validate against the exact authorized submitted receipt, never against
  # arbitrary client-supplied rows. No mutation or provider call.
  def contextual_source_current?
    invitation = client_request_invitation
    return false unless contextual? && invitation && project_intake && intake_scope_revision_id.nil? &&
      invitation&.project_intake_id == project_intake_id &&
      invitation.workspace_id == project_intake&.workspace_id &&
      invitation.submitted_at.present? && invitation.revoked_at.nil? &&
      receipt_digest.to_s.match?(/\A[0-9a-f]{64}\z/)
    projection = Intake::RequirementCandidates.from_submitted_context(
      intake: project_intake, owner: project_intake.workspace&.owner_user)
    projection.fetch("receipt_digest") == receipt_digest &&
      projection.fetch("requirements") == requirements
  rescue Intake::ContextualDiscovery::Invalid, InvitationDraftRevision::IntegrityError, ActiveRecord::RecordNotFound
    false
  end

  private

  def requirements_integrity
    if contextual?
      errors.add(:requirements, "must match the submitted contextual receipt") unless contextual_source_current?
      return
    end
    unless intake_scope_revision_id.present? && receipt_digest.nil? &&
           intake_scope_revision&.project_intake_id == project_intake_id
      errors.add(:intake_scope_revision, "must belong to this intake")
      return
    end
    unless requirements.is_a?(Array) && requirements.length <= 96 &&
           requirements.all? { |row| self.class.valid_row?(row, intake_scope_revision_id) } &&
           requirements.pluck("id").uniq.length == requirements.length
      errors.add(:requirements, "must be traceable candidate requirements")
    end
  end

  def self.valid_row?(row, revision_id)
    row.is_a?(Hash) &&
      row.keys.sort == %w[acceptance_criteria id source statement status] &&
      row["id"].is_a?(String) && row["id"].match?(/\AR-\d{3,6}\z/) &&
      row["source"].is_a?(Hash) &&
      row["source"].keys.sort == %w[revision_id section type] &&
      IntakeScopeSections::KEYS.include?(row["source"]["section"]) &&
      row["source"]["revision_id"] == revision_id &&
      row["source"]["type"] == "intake_scope_revision" &&
      row["statement"].is_a?(String) && row["statement"].length.between?(1, 1600) &&
      %w[suggested unknown excluded].include?(row["status"]) &&
      row["acceptance_criteria"].is_a?(Array) &&
      row["acceptance_criteria"].length <= 8 &&
      row["acceptance_criteria"].all? { |v| v.is_a?(String) && v.length.between?(1, 500) }
  end
end
