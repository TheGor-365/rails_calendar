module Intake
  # Private local pilot only. The owner explicitly saves the exact reviewed
  # receipt; caller cannot supply requirement rows, status or source IDs.
  class PersistContextualRequirements
    def self.call(intake:, owner:, receipt_digest:)
      unless (Rails.env.development? || Rails.env.test?) && ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] == "true"
        raise ContextualDiscovery::Invalid, "Local pilot unavailable"
      end
      unless owner&.role == "owner" && intake.workspace&.owner_user_id == owner.id
        raise ActiveRecord::RecordNotFound
      end
      invitation = intake.client_request_invitation
      raise ActiveRecord::RecordNotFound unless invitation&.document_bound?
      invitation.with_lock do
        intake.with_lock do
          projection = RequirementCandidates.from_submitted_context(intake: intake, owner: owner)
          unless receipt_digest.is_a?(String) && receipt_digest == projection.fetch("receipt_digest")
            raise ContextualDiscovery::Stale, "Receipt changed"
          end
          previous = intake.latest_requirement_set
          if previous&.contextual? && previous.client_request_invitation_id == invitation.id &&
             previous.receipt_digest == receipt_digest && previous.requirements == projection.fetch("requirements")
            next previous
          end
          intake.intake_requirement_sets.create!(
            version: (previous&.version || 0) + 1, client_request_invitation: invitation,
            receipt_digest: receipt_digest, requirements: projection.fetch("requirements"))
        end
      end
    end
  end
end
