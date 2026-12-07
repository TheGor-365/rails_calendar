# Private, append-only owner self-assessment draft, not an approved profile.
class ProfessionalDiscoveryRevision < ApplicationRecord
  belongs_to :professional_profile
  belongs_to :author, class_name: "User"
  self.filter_attributes += [:payload]

  validates :version, numericality: { only_integer: true, greater_than: 0 },
    uniqueness: { scope: :professional_profile_id }
  validates :source_digest, :digest, format: { with: /\A[0-9a-f]{64}\z/ }
  validate :owner_and_integrity
  after_create :record_discovery_change

  def readonly?
    persisted? || super
  end

  def destroy
    raise ActiveRecord::ReadOnlyError, "Discovery history is immutable"
  end

  def expected_digest
    GuidedDiscovery::Plan.digest([professional_profile_id, author_id, version, source_digest, payload])
  end

  private

  def record_discovery_change
    DomainOutboxEvent.enqueue_professional_discovery!(self)
    Activity::Recorder.record_professional_discovery!(workspace: professional_profile.workspace, revision: self)
  end

  def owner_and_integrity
    unless author&.role == "owner" && professional_profile&.workspace&.owner_user_id == author.id
      errors.add(:author, :invalid)
    end
    unless payload.is_a?(Hash) && digest == expected_digest
      errors.add(:payload, :invalid)
    end
  end
end
