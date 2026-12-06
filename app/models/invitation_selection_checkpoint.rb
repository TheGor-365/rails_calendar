# Private uncommitted form snapshot. Never used as canonical AI/provider input.
class InvitationSelectionCheckpoint < ApplicationRecord
  belongs_to :invitation_draft_session
  self.filter_attributes += [:selection_payload]
  validates :base_revision, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :version, format: { with: /\A[0-9a-f]{32}\z/ }
  validates :catalog_digest, format: { with: /\A[0-9a-f]{64}\z/ }
  validates :locale, inclusion: { in: %w[en ru hy es] }
end
