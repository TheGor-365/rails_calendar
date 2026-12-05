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
  validate :pair_matches_package, on: :create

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

  # Only call after the recipient ACL and exact client bytes have been verified.
  def client_presentation_for(approved_document)
    canonical = InvitationDraft::Protocol::Package.new(package, allowed_evidence_ids: allowed_evidence_ids)
    unless package_digest == canonical.digest && canonical.documents(locale: locale).fetch("client") == approved_document &&
           document_for("client") == approved_document
      raise IntegrityError, "Client presentation mismatch"
    end
    canonical.presentation(locale: locale)
  rescue ArgumentError, KeyError, TypeError
    raise IntegrityError, "Invalid client presentation"
  end

  private

  def pair_matches_package
    unless allowed_evidence_ids.is_a?(Array) && allowed_evidence_ids.all? { |id| id.is_a?(String) } &&
           protocol_version == InvitationDraft::Protocol::VERSION
      errors.add(:package, "invalid document contract")
      return
    end
    canonical = InvitationDraft::Protocol::Package.new(package, allowed_evidence_ids: allowed_evidence_ids)
    expected = canonical.documents(locale: locale)
    unless package_digest == canonical.digest && client_document == expected.fetch("client") &&
           owner_document == expected.fetch("owner") &&
           client_digest == Digest::SHA256.hexdigest(expected.fetch("client")) &&
           owner_digest == Digest::SHA256.hexdigest(expected.fetch("owner"))
      errors.add(:package, "document pair does not match canonical content")
    end
  rescue ArgumentError, KeyError, TypeError, NoMethodError
    errors.add(:package, "invalid document contract")
  end

  def snapshot_belongs_to_workspace
    unless professional_context_snapshot&.professional_profile&.workspace_id == invitation_draft_session&.workspace_id
      errors.add(:professional_context_snapshot, "does not belong to draft workspace")
    end
  end
end
