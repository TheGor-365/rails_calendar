# CF0.2: preserve ancestry of a newly issued invitation without reusing a token.
# Nullable additive FK. No automatic backfill or changes to claimed drafts.
class LinkInvitationReissues < ActiveRecord::Migration[8.1]
  def change
    add_reference :client_request_invitations, :reissued_from_invitation,
      null: true, index: { name: "idx_client_invites_reissued_from" },
      foreign_key: { to_table: :client_request_invitations }
  end
end
