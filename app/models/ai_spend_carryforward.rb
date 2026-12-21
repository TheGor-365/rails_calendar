# Settled historical charges retained independently of retired business objects.
# No old results, provider response IDs, prompts, or reconstructed AI attempts.
class AiSpendCarryforward < ApplicationRecord
  belongs_to :owner_user, class_name: "User", optional: true

  validates :request_digest, format: { with: /\A[0-9a-f]{64}\z/ }, uniqueness: true
  validates :subject_kind, inclusion: { in: %w[profile retired_intake] }
  validates :charged_ticks, numericality: { only_integer: true, greater_than_or_equal_to: 0,
    less_than_or_equal_to: 1_000_000_000_000 }
  validates :occurred_at, presence: true
  validate :valid_subject

  def readonly?
    persisted? || super
  end

  private

  def valid_subject
    if subject_kind == "profile"
      errors.add(:owner_user, "must be an owner") unless owner_user&.role == "owner"
    elsif owner_user_id.present?
      errors.add(:owner_user, "must be absent for retired intake")
    end
  end
end
