module Intake
  # Bounded owner annotations. Client-authored facts remain unchanged.
  class ContextualOwnerReview
    ACTIONS = {
      "suggested" => %w[review_required needs_clarification ready_for_technical_review],
      "unknown" => %w[review_required needs_clarification],
      "excluded" => %w[keep_excluded needs_clarification]
    }.transform_values { |actions| (actions + ["custom"]).freeze }.freeze
    MAX_NOTE = 200

    def self.valid_annotation?(annotation, row:, owner_id:, version:)
      annotation.is_a?(Hash) && annotation.keys.sort == %w[author_role author_user_id disposition note requirement_version] &&
        annotation["author_role"] == "owner" && annotation["author_user_id"] == owner_id &&
        ACTIONS.fetch(row["status"], []).include?(annotation["disposition"]) &&
        annotation["note"].is_a?(String) && annotation["note"].length <= MAX_NOTE &&
        annotation["note"] == annotation["note"].strip &&
        (annotation["disposition"] != "custom" || annotation["note"].present?) &&
        version.is_a?(Integer) && annotation["requirement_version"].is_a?(Integer) &&
        annotation["requirement_version"].between?(1, version)
    end

    def self.call(intake:, owner:, receipt_digest:, base_version:, requirement_id:, disposition:, note:)
      unless (Rails.env.development? || Rails.env.test?) && ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] == "true"
        raise ContextualDiscovery::Invalid, "Local pilot unavailable"
      end
      raise ActiveRecord::RecordNotFound unless owner&.role == "owner" && intake.workspace&.owner_user_id == owner.id
      invitation = intake.client_request_invitation
      raise ActiveRecord::RecordNotFound unless invitation&.document_bound?
      unless base_version.is_a?(Integer) && base_version.positive? &&
             requirement_id.is_a?(String) && disposition.is_a?(String) &&
             note.is_a?(String) && note.length <= MAX_NOTE && receipt_digest.is_a?(String)
        raise ContextualDiscovery::Invalid, "Invalid owner review"
      end

      invitation.with_lock do
        intake.with_lock do
          current = intake.latest_requirement_set
          unless current&.contextual? && current.receipt_digest == receipt_digest && current.contextual_source_current?
            raise ContextualDiscovery::Stale, "Source must be saved and current"
          end
          row = current.requirements.find { |item| item.fetch("id") == requirement_id }
          unless row && ACTIONS.fetch(row.fetch("status"), []).include?(disposition)
            raise ContextualDiscovery::Invalid, "Unsupported review decision"
          end
          raise ContextualDiscovery::Invalid, "Custom review requires text" if disposition == "custom" && note.strip.empty?
          annotation = {
            "author_role" => "owner", "author_user_id" => owner.id,
            "disposition" => disposition, "note" => note.strip,
            "requirement_version" => current.version + 1
          }
          existing = row["owner_review"]
          same = existing && existing.except("requirement_version") == annotation.except("requirement_version")
          if same && (base_version == current.version ||
              (base_version == current.version - 1 && existing["requirement_version"] == current.version))
            next current
          end
          raise ContextualDiscovery::Stale, "Requirement version changed" unless base_version == current.version
          rows = current.requirements.map do |item|
            item.fetch("id") == requirement_id ? item.merge("owner_review" => annotation) : item
          end
          intake.intake_requirement_sets.create!(version: current.version + 1,
            client_request_invitation: invitation, receipt_digest: receipt_digest, requirements: rows)
        end
      end
    end
  end
end
