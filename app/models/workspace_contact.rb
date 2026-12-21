# Canonical relationship, not a duplicate of the client account.
class WorkspaceContact < ApplicationRecord
  belongs_to :workspace
  belongs_to :client_user, class_name: "User"

  validate :verified_client

  def self.record!(workspace_id:, client_user_id:)
    return unless workspace_id && client_user_id
    client = User.find_by(id: client_user_id)
    return unless client&.verified_client?
    create_or_find_by!(workspace_id: workspace_id, client_user_id: client_user_id)
  end

  def invitations_paused?
    owner_invites_paused_at.present? || client_invites_paused_at.present?
  end

  private

  def verified_client
    errors.add(:client_user, :invalid) unless client_user&.verified_client?
  end
end
