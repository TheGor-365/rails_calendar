require "digest"

# An append-only, owner-private snapshot. Both file bodies live on the same row
# so a transaction cannot expose a half-created pair. No public blob routes.
class InvitationDraftRevision < ApplicationRecord
  class IntegrityError < StandardError; end

  belongs_to :invitation_draft_session
  belongs_to :professional_context_snapshot

  validates :number, numericality: { only_integer: true, greater_than: 0 }
  validates :locale, inclusion: { in: %w[en ru hy es] }
  validates :protocol_version, presence: true
  validates :source_digest, :context_digest, :package_digest, :client_digest, :owner_digest,
    format: { with: /\A[0-9a-f]{64}\z/ }
  validates :client_document, :owner_document, presence: true
  validate :snapshot_belongs_to_workspace

  def readonly?
    persisted? || super
  end

  def metadata
    { number: number, locale: locale, package_digest: package_digest,
      source_digest: source_digest, context_digest: context_digest,
      client_digest: client_digest, owner_digest: owner_digest, created_at: created_at }
  end

  def document_for(audience)
    body, expected = case audience
    when "client" then [client_document, client_digest]
    when "owner" then [owner_document, owner_digest]
    else raise ArgumentError, "Unknown document audience"
    end
    raise IntegrityError, "Document integrity check failed" unless Digest::SHA256.hexdigest(body) == expected
    body
  end

  private

  def snapshot_belongs_to_workspace
    unless professional_context_snapshot&.professional_profile&.workspace_id == invitation_draft_session&.workspace_id
      errors.add(:professional_context_snapshot, "does not belong to draft workspace")
    end
  end
end
