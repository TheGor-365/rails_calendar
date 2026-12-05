# A single scoped owner proposal and one-time invitation.
# The owner-authored seed is never treated as an accepted client requirement.
class ClientRequestInvitation < ApplicationRecord
  TTL = 48.hours
  FACT_KEYS = %w[title project_type goal].freeze
  FACT_STATES = %w[suggested confirmed unknown].freeze

  belongs_to :workspace
  belongs_to :invitation_draft_revision, optional: true
  belongs_to :owner_ai_entry, class_name: "AiSpendEntry", optional: true
  belongs_to :recipient_user, class_name: "User", optional: true
  belongs_to :claimed_by_user, class_name: "User", optional: true
  belongs_to :project_intake, optional: true
  belongs_to :reissued_from_invitation, class_name: "ClientRequestInvitation", optional: true
  has_many :reissued_invitations, class_name: "ClientRequestInvitation",
           foreign_key: :reissued_from_invitation_id, inverse_of: :reissued_from_invitation

  validates :token_digest, presence: true, uniqueness: true,
            format: { with: /\A[0-9a-f]{64}\z/ }
  validates :seed_title, presence: true, length: { maximum: 120 }
  validates :seed_project_type, inclusion: { in: ProjectIntake::TYPES }
  validates :seed_goal, presence: true, length: { minimum: 10, maximum: 1200 }
  validates :expires_at, presence: true
  validate :service_versions_are_published, on: :create
  validate :valid_fact_reviews
  validate :valid_brief_choices
  validates :brief_notes, length: { maximum: 350 }
  validates :approved_client_preview, length: { maximum: 1200 }
  validate :owner_ai_entry_is_scoped
  validate :reissue_source_is_scoped, on: :create
  validate :addressed_recipient_is_verified, on: :create
  validate :document_binding_is_scoped
  validate :document_binding_is_immutable, on: :update

  def document_bound?
    invitation_draft_revision_id.present?
  end

  # Internal recipient-only projection. Do not expose the revision itself or
  # owner document in controllers, serializers, notifications or AI context.
  def approved_document_for_recipient!(client)
    unless document_bound? && client&.verified_client? && client.id == recipient_user_id &&
           !%i[expired revoked].include?(state)
      raise ActiveRecord::RecordNotFound
    end
    bound_client_document!
  end

  # Owner receipt/export is scoped separately from recipient access and works
  # for historical expired/revoked receipts. No client draft or private AI body.
  def approved_document_for_owner!(owner)
    unless document_bound? && owner&.role == "owner" && owner.id == workspace.owner_user_id
      raise ActiveRecord::RecordNotFound
    end
    bound_client_document!
  end

  # The original approved document remains a reference, not a client
  # requirement. Never copy its body into the editable goal or AI context.
  def approved_document_for_claimed_request!(client:, intake:)
    unless claimed_at.present? && claimed_by_user_id == client&.id &&
           project_intake_id == intake&.id && intake&.client_user_id == client&.id &&
           intake&.workspace_id == workspace_id
      raise InvitationDraftRevision::IntegrityError, "Claimed request lineage mismatch"
    end
    approved_document_for_recipient!(client)
  end

  def addressed?
    recipient_user_id.present?
  end

  def self.addressed_to(client)
    where(recipient_user_id: client.id)
  end

  def self.unread_addressed_to(client)
    addressed_to(client).where(recipient_read_at: nil, claimed_at: nil, revoked_at: nil)
      .where("expires_at > ?", Time.current)
  end

  def unread_for_recipient?
    addressed? && recipient_read_at.nil? && state == :invited
  end

  def addressed_recipient_is_verified
    return unless addressed?
    errors.add(:recipient_user, :invalid) unless recipient_user&.verified_client?
    errors.add(:delivery_key, :invalid) unless delivery_key.to_s.match?(/\A[0-9a-f]{32}\z/)
  end

  def self.digest_for(raw_token)
    OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, "rc-e2-invitation-v1:#{raw_token}")
  end

  def state
    return :revoked if revoked_at.present?
    return :submitted if submitted_at.present?
    return :claimed if claimed_at.present?
    return :expired if expires_at <= Time.current
    :invited
  end

  def fact_state(key)
    client_fact_reviews.fetch(key.to_s, "suggested")
  end

  def published_versions
    ServiceOfferingVersion.joins(:service_offering)
      .where(id: service_version_ids)
      .where(service_offerings: { workspace_id: workspace_id })
      .where("service_offerings.published_version_id = service_offering_versions.id")
      .order(:id).to_a
  end

  def valid_published_versions?
    ids = service_version_ids
    ids.is_a?(Array) && ids.size <= 6 && ids.uniq.size == ids.size &&
      ids.all? { |id| id.is_a?(Integer) && id.positive? } &&
      published_versions.size == ids.size
  end

  # Enqueue within the same transaction as the invitation change.
  # Existing after_commit events remain as immediate, idempotent projections.
  after_create :record_recipient_contact
  after_create :enqueue_invitation_issued
  after_update :enqueue_invitation_transitions
  after_create_commit :record_invitation_issued
  after_update_commit :record_invitation_transitions

  def record_recipient_contact
    WorkspaceContact.record!(workspace_id: workspace_id, client_user_id: recipient_user_id)
  end

  def enqueue_invitation_issued
    DomainOutboxEvent.enqueue_invitation_transition!(self, kind: "invitation_issued")
  end

  def enqueue_invitation_transitions
    { "claimed_at" => "invitation_claimed", "submitted_at" => "invitation_submitted",
      "revoked_at" => "invitation_revoked" }.each do |attribute, kind|
      next unless saved_change_to_attribute?(attribute) && public_send(attribute).present?
      DomainOutboxEvent.enqueue_invitation_transition!(self, kind: kind)
    end
  end

  def record_invitation_issued
    Activity::Recorder.record!(workspace: workspace, subject: self,
      kind: "invitation_issued", title: seed_title, occurred_at: created_at)
  end

  def record_invitation_transitions
    { "claimed_at" => "invitation_claimed", "submitted_at" => "invitation_submitted",
      "revoked_at" => "invitation_revoked" }.each do |attribute, kind|
      next unless saved_change_to_attribute?(attribute) && public_send(attribute).present?
      Activity::Recorder.record!(workspace: workspace, subject: self,
        kind: kind, title: seed_title, occurred_at: public_send(attribute))
    end
  end


  private

  def bound_client_document!
    row = invitation_draft_revision
    unless row && row.invitation_draft_session.workspace_id == workspace_id &&
           row.client_digest == approved_document_digest
      raise InvitationDraftRevision::IntegrityError, "Delivery binding integrity check failed"
    end
    row.document_for("client")
  end

  def document_binding_is_scoped
    unless document_bound?
      if approved_document_digest.present? || document_approved_at.present?
        errors.add(:invitation_draft_revision, :invalid)
      end
      return
    end

    row = invitation_draft_revision
    valid = row && row.invitation_draft_session.workspace_id == workspace_id &&
      addressed? && delivery_key.to_s.match?(/\A[0-9a-f]{32}\z/) &&
      document_approved_at.present? && approved_document_digest == row.client_digest &&
      seed_title == row.package.fetch("title") && owner_ai_entry_id.nil? &&
      approved_client_preview.nil? && reissued_from_invitation_id.nil? &&
      service_version_ids == [] && brief_selections == {} && brief_decisions == {} && brief_notes.nil?
    errors.add(:invitation_draft_revision, :invalid) unless valid
  end

  def document_binding_is_immutable
    return unless attribute_in_database("invitation_draft_revision_id").present? || document_bound?

    fields = %w[invitation_draft_revision_id approved_document_digest document_approved_at
      workspace_id recipient_user_id delivery_key token_digest seed_title seed_project_type seed_goal
      service_version_ids approved_client_preview owner_ai_entry_id reissued_from_invitation_id
      brief_selections brief_decisions brief_notes expires_at]
    errors.add(:invitation_draft_revision, :invalid) if fields.any? { |field| will_save_change_to_attribute?(field) }
  end

  def reissue_source_is_scoped
    return unless reissued_from_invitation_id

    source = reissued_from_invitation
    if source.nil? || source.workspace_id != workspace_id || source.id == id || source.document_bound?
      errors.add(:reissued_from_invitation, "must belong to the same workspace")
    end
  end

  def valid_fact_reviews
    ok = client_fact_reviews.is_a?(Hash) &&
      client_fact_reviews.all? { |key, value| FACT_KEYS.include?(key) && FACT_STATES.include?(value) }
    errors.add(:client_fact_reviews, "contains an unsupported fact decision") unless ok
  end

  def valid_brief_choices
    errors.add(:brief_selections, "contains unsupported choices") unless InvitationBriefTaxonomy.valid?(brief_selections)
    errors.add(:brief_decisions, "contains unsupported choices") unless InvitationBriefTaxonomy.valid_decisions?(brief_decisions)
  end

  def owner_ai_entry_is_scoped
    return if owner_ai_entry_id.blank?
    entry = owner_ai_entry
    valid = entry&.status == "settled" && entry&.operation == OwnerAi::Composer::VERSION &&
      entry.professional_profile_id == workspace.professional_profile&.id &&
      entry.result.is_a?(Hash) && OwnerAi::PageActionRegistry.allowed?(:invitation, entry.result["purpose"])
    errors.add(:owner_ai_entry, "must be an authorized, settled invitation AI draft") unless valid
  end

  def service_versions_are_published
    errors.add(:service_version_ids, "must be unique published versions from this workspace") unless valid_published_versions?
  end
end
