require "digest"
require "json"

module Intake
  # Owner-private, deterministic engineering preparation. A unit is a review
  # obligation with exact source references, not an agreed design, test or price.
  # No write, provider call, publication or legacy scope conversion.
  class ContextualEngineeringDraft
    VERSION = "contextual_engineering_v1".freeze
    UNITS = {
      "requirements" => %w[review_scope review_exclusions review_unknowns],
      "capacity" => %w[verify_capacity_policy verify_capacity_parameters],
      "concurrency" => %w[inspect_transaction_boundary inspect_concurrent_requests],
      "acceptance" => %w[derive_acceptance_from_reviewed_scenarios],
      "time_rules" => %w[verify_business_timezone verify_time_boundaries],
      "notification" => %w[verify_confirmation_channel verify_delivery_prerequisites],
      "access" => %w[verify_authorized_environment_access],
      "verification" => %w[verify_reproduction_and_test_evidence],
      "rollout" => %w[review_environment_and_rollback_prerequisites],
      "diagnosis" => %w[review_reproduction_evidence inspect_actual_code],
      "estimate" => %w[estimate_only_after_scope_and_prerequisites_review]
    }.transform_values(&:freeze).freeze
    DIGEST = /\A[0-9a-f]{64}\z/

    def self.for_owner(intake:, owner:)
      projection = RequirementCandidates.from_submitted_context(intake: intake, owner: owner)
      compile(projection: projection, intake_id: intake.id, workspace_id: intake.workspace_id)
    end

    # Use the canonical saved requirement version when preparing engineering
    # work. A historical or corrupted snapshot is not a current source.
    def self.from_saved_set(intake:, owner:, set_id:, version:)
      raise ActiveRecord::RecordNotFound unless owner&.role == "owner" &&
        intake.workspace&.owner_user_id == owner.id
      set = intake.intake_requirement_sets.find_by!(id: set_id, version: version)
      unless intake.latest_requirement_set&.id == set.id && set.contextual? && set.contextual_source_current?
        raise ContextualDiscovery::Stale, "Saved requirements no longer match current source"
      end
      compile(projection: {
        "version" => "contextual_candidates_v1",
        "receipt_digest" => set.receipt_digest,
        "project_type" => set.client_request_invitation.seed_project_type,
        "requirements" => set.requirements
      }, intake_id: intake.id, workspace_id: intake.workspace_id).merge(
        "source_state" => "saved", "saved_requirement_id" => set.id,
        "saved_requirement_version" => set.version)
    end

    # Internal pure compiler. Only server-derived projections may reach this
    # method in a controller. Canonical key ordering also survives JSONB round trips.
    def self.compile(projection:, intake_id:, workspace_id:)
      unless projection.fetch("version") == "contextual_candidates_v1" &&
             projection.fetch("receipt_digest").match?(DIGEST)
        raise ArgumentError, "Invalid candidate version"
      end

      rows = projection.fetch("requirements").sort_by { |row| [row.fetch("id").split("-").last.to_i, row.fetch("id")] }
      unless rows.any? && rows.map { |row| row.fetch("id") }.uniq.size == rows.size
        raise ArgumentError, "Invalid requirement IDs"
      end
      project_type = projection.fetch("project_type")
      units = UNITS.map do |key, checks|
        # Untyped scope/exclusion/unknown rows have no proven narrower dependency.
        # Conservatively bind them to every unit rather than claim false freshness.
        relevant = rows.select { |row| key == "requirements" || !row.key?("impact_keys") || row.fetch("impact_keys").include?(key) }
        unresolved = relevant.select { |row| row.fetch("status") == "unknown" ||
          %w[needs_clarification custom].include?(row.dig("owner_review", "disposition")) }.pluck("id")
        refs = relevant.map do |row|
          { "requirement_id" => row.fetch("id"), "question_id" => row.fetch("source").fetch("question_id"),
            "answer_revision" => row.fetch("source").fetch("answer_revision"),
            "source_revision_id" => row.fetch("source").fetch("revision_id"),
            "digest" => fingerprint(row) }
        end
        # Untyped facts are conservative dependencies, not evidence that a
        # booking-specific engineering activity is relevant to this project.
        grounded = key == "requirements" || relevant.any? { |row| row.fetch("impact_keys", []).include?(key) }
        state = if !grounded
          "not_grounded"
        elsif unresolved.any?
          "unresolved"
        else
          "review_required"
        end
        {
          "key" => key, "state" => state, "source_refs" => refs,
          "unresolved_requirement_ids" => unresolved,
          "review_steps" => grounded ? checks : [],
          "input_digest" => fingerprint([VERSION, intake_id, workspace_id, project_type, key, refs])
        }
      end
      {
        "version" => VERSION, "intake_id" => intake_id, "workspace_id" => workspace_id,
        "project_type" => project_type, "receipt_digest" => projection.fetch("receipt_digest"),
        "state" => "private_draft", "approval_ready" => false,
        "requirements" => rows, "artifacts" => units
      }
    end

    # Compare two server-generated snapshots of the same intake. Recompute all
    # digests from current sources; the result is a review/invalidation decision,
    # never authorization to copy or publish a historical artifact.
    def self.changes(previous:, current:)
      unless [previous, current].all? { |snapshot| snapshot.fetch("version") == VERSION } &&
             %w[intake_id workspace_id].all? { |key| previous.fetch(key) == current.fetch(key) }
        raise ArgumentError, "Engineering drafts must belong to one intake"
      end
      before = previous.fetch("artifacts").index_by { |unit| unit.fetch("key") }
      after = current.fetch("artifacts").index_by { |unit| unit.fetch("key") }
      unless [before, after].all? { |units| units.keys.sort == UNITS.keys.sort }
        raise ArgumentError, "Invalid artifact catalog"
      end
      UNITS.keys.to_h do |key|
        old_digest = before.fetch(key).fetch("input_digest")
        new_digest = after.fetch(key).fetch("input_digest")
        unless [old_digest, new_digest].all? { |digest| digest.is_a?(String) && digest.match?(DIGEST) }
          raise ArgumentError, "Invalid artifact digest"
        end
        [key, old_digest == new_digest ? "unchanged" : "stale"]
      end
    end

    def self.fingerprint(value)
      Digest::SHA256.hexdigest(JSON.generate(canonical(value)))
    end

    def self.canonical(value)
      case value
      when Hash then value.sort.to_h.transform_values { |entry| canonical(entry) }
      when Array then value.map { |entry| canonical(entry) }
      else value
      end
    end
    private_class_method :canonical, :fingerprint
  end
end
