class AddAddressedInvitationDelivery < ActiveRecord::Migration[8.1]
  def change
    add_reference :client_request_invitations, :recipient_user, null: true, foreign_key: { to_table: :users }
    add_column :client_request_invitations, :recipient_read_at, :datetime
    add_column :client_request_invitations, :delivery_key, :string, limit: 32
    add_index :client_request_invitations, [:workspace_id, :delivery_key], unique: true,
      where: "delivery_key IS NOT NULL", name: "idx_invites_workspace_delivery_key"
  end
end
