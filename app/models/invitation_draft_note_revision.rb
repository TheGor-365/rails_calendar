# Private owner annotation, not an amendment of the signed document.
class InvitationDraftNoteRevision < ApplicationRecord
  belongs_to :invitation_draft_revision
  belongs_to :author, class_name: "User"
  self.filter_attributes += [:note]

  validates :requirement_id, format: { with: /\AR-[0-9]+\z/ }, length: { maximum: 40 }
  validates :version, numericality: { only_integer: true, greater_than: 0 }
  validates :note, length: { maximum: 200 }
  validate :exact_owner_and_block

  def readonly?
    persisted? || super
  end

  private

  def exact_owner_and_block
    row = invitation_draft_revision
    unless author&.role == "owner" && row&.invitation_draft_session&.workspace&.owner_user_id == author.id
      errors.add(:author, :invalid)
    end
    unless row&.package&.fetch("blocks", [])&.any? { |block| block["id"] == requirement_id }
      errors.add(:requirement_id, :invalid)
    end
    errors.add(:note, :invalid) unless note.is_a?(String) && note == note.strip
  end
end
