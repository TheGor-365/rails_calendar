require "digest"

module OwnerAi
  # A review token is NOT approval or an AI-session budget. The future
  # paid operation must call authorize! immediately before reservation and
  # enforce its existing budget, actor/request policy and idempotency.
  # No provider call or business write is performed by this service.
  class TaskContextReview
    PURPOSE = "owner-task-context-review-v1"
    OPERATION = "plan_outline"
    TTL = 10.minutes

    def self.prepare(owner:, draft_id:, operation:, brief:)
      context, profile, text = sources!(owner: owner, draft_id: draft_id,
        operation: operation, brief: brief)
      binding = binding_for(owner: owner, context: context, profile: profile, text: text)
      {
        "operation" => OPERATION,
        "context_revision" => context.fetch("context_revision"),
        "approved_profile_version" => profile.snapshot.version,
        "approved_public_facts" => profile.public_facts,
        "provider_preview" => provider_projection(context),
        "provider_sharing" => "not_authorized",
        "review_token" => verifier.generate(binding, purpose: PURPOSE, expires_in: TTL)
      }
    end

    def self.authorize!(**attributes)
      authorize_bound!(**attributes).fetch(:projection)
    end

    def self.authorize_bound!(owner:, draft_id:, operation:, brief:, review_token:, share_approved:, paid_consent:)
      unless share_approved == true && paid_consent == true &&
             review_token.is_a?(String) && review_token.bytesize.between?(1, 8192)
        raise InvitationDraftSession::Invalid, "Explicit task sharing and paid consent required"
      end
      signed = verifier.verified(review_token, purpose: PURPOSE)
      unless signed.is_a?(Hash) && signed["owner_id"] == owner&.id &&
             signed["draft_id"] == draft_id && signed["operation"] == operation
        raise InvitationDraftSession::Invalid, "Review invalid or expired"
      end

      context, profile, text = sources!(owner: owner, draft_id: draft_id,
        operation: operation, brief: brief)
      current = binding_for(owner: owner, context: context, profile: profile, text: text)
      raise InvitationDraftSession::Conflict unless current == signed

      # Return only the exact metadata reviewed for the specific task/purpose,
      # never the signed token, local receipt IDs or client/owner document text.
      { projection: provider_projection(context), binding: current }
    end

    def self.sources!(owner:, draft_id:, operation:, brief:)
      unless (Rails.env.development? || Rails.env.test?) &&
             ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] == "true" &&
             operation == OPERATION && OperationRegistry.fetch(operation) &&
             draft_id.is_a?(Integer) && draft_id.positive? &&
             brief.is_a?(String) && brief.strip.length.between?(12, 1200)
        raise InvitationDraftSession::Invalid, "Invalid task review"
      end
      context = TaskContext.read(owner: owner, draft_id: draft_id)
      workspace = Workspace.find_by!(owner_user_id: owner.id)
      profile = ApprovedProfileContext.new(workspace: workspace)
      raise InvitationDraftSession::Conflict unless profile.snapshot
      [context, profile, brief.strip]
    rescue ActiveRecord::RecordNotFound
      raise InvitationDraftSession::Invalid, "Invalid task review"
    end

    def self.binding_for(owner:, context:, profile:, text:)
      { "owner_id" => owner.id, "draft_id" => context.fetch("task_id"),
        "operation" => OPERATION, "context_revision" => context.fetch("context_revision"),
        "profile_id" => profile.profile.id, "profile_version" => profile.snapshot.version,
        "profile_digest" => profile.snapshot.digest, "brief_digest" => Digest::SHA256.hexdigest(text) }
    end

    def self.provider_projection(context)
      context.slice("version", "task_revision", "task_state", "latest_document_number", "more_receipts")
        .merge("receipts" => context.fetch("receipts").map { |row| row.slice("document_number", "state") })
    end

    def self.verifier
      Rails.application.message_verifier(PURPOSE)
    end
    private_class_method :sources!, :binding_for, :provider_projection, :verifier
  end
end
