# Immutable owner-workspace event index, not a replacement for authoritative models.
# Do not store invitation tokens, private client answers, prompts or credentials.
class ActivityEvent < ApplicationRecord
  belongs_to :workspace
  has_many :activity_event_reads, dependent: :restrict_with_exception

  KINDS = %w[invitation_issued invitation_claimed invitation_submitted invitation_revoked
             intake_created requirements_saved ai_attempted ai_settled ai_uncertain
             ai_cancelled conversation_created ai_reply_saved
             service_published service_unpublished scope_revision_saved profile_discovery_saved].freeze
  # Keep the legacy UI kind catalogue unchanged until all request-level
  # consumers explicitly opt in to the saved-task pilot.
  DRAFT_KINDS = %w[invitation_draft_created invitation_draft_selection_saved].freeze
  DRAFT_SUBJECT_TYPE = "InvitationDraftSession".freeze
  SUBJECT_TYPES = %w[ClientRequestInvitation ProjectIntake IntakeRequirementSet
                     AiSpendEntry OwnerAiConversation OwnerAiMessage
                     ServiceOfferingPublication IntakeScopeRevision InvitationDraftSession ProfessionalDiscoveryRevision].freeze

  # Hide immutable events derived from an invitation-linked, unsubmitted draft.
  # Keep the original event history intact: it becomes visible on submission.
  # Owner-authored invitation events are intentionally left visible.
  scope :visible_for_owner, ->(include_saved_tasks: false) {
    private_intakes = ClientRequestInvitation.where(submitted_at: nil)
      .where.not(project_intake_id: nil).select(:project_intake_id)
    # All legacy consumers remain default-deny. Opt-in still excludes
    # invalid kind/subject pairs and foreign or missing sources.
    visible = if include_saved_tasks == true
      where(<<~SQL.squish, DRAFT_SUBJECT_TYPE, DRAFT_KINDS, DRAFT_SUBJECT_TYPE, DRAFT_KINDS)
        (activity_events.subject_type <> ? AND activity_events.kind NOT IN (?))
        OR (activity_events.subject_type = ? AND activity_events.kind IN (?) AND EXISTS (
          SELECT 1 FROM invitation_draft_sessions
          WHERE invitation_draft_sessions.id = activity_events.subject_id
          AND invitation_draft_sessions.workspace_id = activity_events.workspace_id
        ))
      SQL
    else
      where.not(subject_type: DRAFT_SUBJECT_TYPE).where.not(kind: DRAFT_KINDS)
    end
    visible.where(<<~SQL.squish)
      (activity_events.subject_type <> 'ProfessionalDiscoveryRevision' AND activity_events.kind <> 'profile_discovery_saved')
      OR (activity_events.subject_type = 'ProfessionalDiscoveryRevision' AND activity_events.kind = 'profile_discovery_saved' AND EXISTS (
        SELECT 1 FROM professional_discovery_revisions
        JOIN professional_profiles ON professional_profiles.id = professional_discovery_revisions.professional_profile_id
        JOIN workspaces ON workspaces.id = professional_profiles.workspace_id
        WHERE professional_discovery_revisions.id = activity_events.subject_id
        AND workspaces.id = activity_events.workspace_id
        AND workspaces.owner_user_id = professional_discovery_revisions.author_id
      ))
    SQL
      .where.not(subject_type: "ProjectIntake", subject_id: private_intakes)
      .where.not(subject_type: "IntakeScopeRevision",
        subject_id: IntakeScopeRevision.where(project_intake_id: private_intakes).select(:id))
      .where.not(subject_type: "IntakeRequirementSet",
        subject_id: IntakeRequirementSet.where(project_intake_id: private_intakes).select(:id))
      .where.not(subject_type: "AiSpendEntry",
        subject_id: AiSpendEntry.where(project_intake_id: private_intakes).select(:id))
  }

  validates :event_key, presence: true, length: { maximum: 180 },
    uniqueness: { scope: :workspace_id }
  validates :kind, inclusion: { in: KINDS + DRAFT_KINDS }
  validates :subject_type, inclusion: { in: SUBJECT_TYPES }
  validates :subject_id, numericality: { only_integer: true, greater_than: 0 }
  validates :title, presence: true, length: { maximum: 180 }
  validates :occurred_at, presence: true
  validate :safe_metadata
  validate :draft_kind_matches_subject
  validate :discovery_kind_matches_subject

  def readonly?
    persisted?
  end

  def destroy
    raise ActiveRecord::ReadOnlyError, "Activity history is immutable"
  end

  private

  def draft_kind_matches_subject
    return if DRAFT_KINDS.include?(kind) == (subject_type == DRAFT_SUBJECT_TYPE)
    errors.add(:kind, "does not match saved-task subject")
  end

  def discovery_kind_matches_subject
    return if (kind == "profile_discovery_saved") == (subject_type == "ProfessionalDiscoveryRevision")
    errors.add(:kind, "does not match discovery subject")
  end

  def safe_metadata
    return if metadata.is_a?(Hash) && metadata.keys.sort == %w[operation status version].intersection(metadata.keys).sort &&
      metadata.to_json.bytesize <= 512
    errors.add(:metadata, "contains unsupported fields")
  end
end
