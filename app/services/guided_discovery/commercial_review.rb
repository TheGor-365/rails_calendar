module GuidedDiscovery
  # Review of already settled, revalidated private hypotheses. Accepted
  # candidates are not owner evidence, an approved service or a publication.
  # Ordinary reviews preserve prior candidates, facts and manual edits.
  # Separate explicit lifecycle commands can replace or revoke hypotheses.
  class CommercialReview
    class Invalid < StandardError; end
    VERSION = "professional_commercial_review_v1".freeze
    KINDS = {
      "professional_opportunity_v1" => %w[services],
      "professional_portfolio_faq_v1" => %w[cases faq]
    }.freeze
    MAX_DECISIONS = 18

    def self.apply(plan:, settled:, expected_digest:, decisions:, actor_id:, source_digest:, base_revision:, revision_digest:)
      AdaptivePlan.progress(plan)
      unless actor_id.is_a?(Integer) && actor_id.positive? && base_revision.is_a?(Integer) && base_revision.positive? &&
          [source_digest, revision_digest, expected_digest].all? { |value| value.is_a?(String) && Quality::SHA.match?(value) } &&
          settled.is_a?(Hash) && KINDS.key?(settled["operation"]) &&
          settled["request_digest"].is_a?(String) && Quality::SHA.match?(settled["request_digest"]) &&
          decisions.is_a?(Hash) && decisions.size <= MAX_DECISIONS &&
          decisions.keys.all? { |id| id.is_a?(String) } && decisions.values.all? { |decision| %w[accept reject].include?(decision) }
        raise Invalid, "Explicit commercial review required"
      end
      preview = settled.fetch("preview")
      unless preview.is_a?(Hash) && preview["digest"] == expected_digest &&
          Plan.digest(preview.except("digest")) == expected_digest &&
          preview["visibility"] == "private" && preview["publication_allowed"] == false
        raise Invalid, "Commercial preview changed"
      end
      kind = settled.fetch("operation")
      request = settled.fetch("request_digest")
      history = plan.fetch("commercial_reviews", {}).dup
      registry = plan.fetch("commercial_candidates", {}).dup
      raise Invalid, "Commercial result already reviewed" if history.key?(request)

      rows = KINDS.fetch(kind).flat_map do |group|
        preview.fetch(group).map { |row| [group, row] }
      end
      ids = rows.map { |_, row| row.fetch("id") }
      unless ids.uniq == ids && ids.sort == decisions.keys.sort && rows.size <= MAX_DECISIONS &&
          rows.all? { |_, row| row["visibility"] == "private" && row["publication_allowed"] == false }
        raise Invalid, "Review every private commercial candidate"
      end

      outcomes = rows.sort_by { |_, row| row.fetch("id") }.to_h do |group, row|
        id = row.fetch("id")
        digest = Plan.digest(row)
        decision = decisions.fetch(id)
        existing = registry[id]
        outcome = if decision == "reject"
          "rejected"
        elsif plan.fetch("commercial_candidate_revocations", {}).key?(id)
          "revocation_preserved"
        elsif existing
          existing.fetch("candidate_digest") == digest ? "already_retained" : "existing_preserved"
        else
          registry[id] = { "group" => group, "candidate_digest" => digest, "candidate" => row,
            "review_request_digest" => request, "source_digest" => source_digest,
            "base_revision" => base_revision, "revision_digest" => revision_digest,
            "state" => "private_reviewed_candidate", "publication_allowed" => false,
            "requires_revalidation" => true }
          "retained"
        end
        [id, { "decision" => decision, "outcome" => outcome, "candidate_digest" => digest }]
      end
      history[request] = { "version" => VERSION, "operation" => kind,
        "source_digest" => source_digest, "base_revision" => base_revision,
        "revision_digest" => revision_digest, "preview_digest" => expected_digest,
        "packet_digest" => preview.fetch("packet_digest"), "actor_id" => actor_id,
        "state" => rows.empty? ? "no_change_reviewed" : "reviewed",
        "decisions" => outcomes }
      if preview.key?("recovered_from")
        history.fetch(request)["recovered_from"] = preview.fetch("recovered_from")
      end
      plan.merge("commercial_reviews" => history, "commercial_candidates" => registry)
    rescue AdaptivePlan::Invalid, KeyError, TypeError, ArgumentError => error
      raise Invalid, error.message
    end
    def self.replace(plan:, preview:, candidate_id:, expected_candidate_digest:, review_request_digest:,
      expected_replacement_digest:, actor_id:, source_digest:, base_revision:, revision_digest:)
      retained = current_candidate!(plan, candidate_id, expected_candidate_digest, actor_id)
      review = plan.fetch("commercial_reviews").fetch(review_request_digest)
      group = retained.fetch("group")
      unless review.fetch("actor_id") == actor_id && review.fetch("version") == VERSION &&
          KINDS.fetch(review.fetch("operation")).include?(group) && review.fetch("source_digest") == source_digest &&
          review.fetch("decisions").fetch(candidate_id).values_at("decision", "outcome", "candidate_digest") ==
            ["accept", "existing_preserved", expected_replacement_digest] &&
          expected_candidate_digest != expected_replacement_digest &&
          preview.is_a?(Hash) && Plan.digest(preview.except("digest")) == preview.fetch("digest") &&
          preview.fetch("visibility") == "private" && preview.fetch("publication_allowed") == false
        raise Invalid, "Replacement requires an explicitly reviewed current hypothesis"
      end
      matches = preview.fetch(group).select { |item| item.fetch("id") == candidate_id }
      raise Invalid, "Replacement must identify exactly one candidate" unless matches.one?
      candidate = matches.first
      unless candidate.fetch("visibility") == "private" && candidate.fetch("publication_allowed") == false &&
          Plan.digest(candidate) == expected_replacement_digest
        raise Invalid, "Replacement candidate changed"
      end
      event = lifecycle_event("replace", candidate_id, retained, actor_id, source_digest, base_revision, revision_digest)
        .merge("replacement_digest" => expected_replacement_digest, "replacement_review_request_digest" => review_request_digest)
      event_digest = Plan.digest(event)
      replacement = retained.merge(review.slice("source_digest", "base_revision", "revision_digest")).merge(
        "candidate" => candidate, "candidate_digest" => expected_replacement_digest,
        "review_request_digest" => review_request_digest, "replacement_event_digest" => event_digest)
      plan.merge("commercial_candidates" => plan.fetch("commercial_candidates").merge(candidate_id => replacement),
        "commercial_candidate_replacements" => plan.fetch("commercial_candidate_replacements", {}).merge(event_digest => event))
    rescue AdaptivePlan::Invalid, KeyError, TypeError, ArgumentError, NoMethodError => error
      raise Invalid, error.message
    end

    # A revocation is a permanent tombstone within this draft. Recovery of
    # a settled result cannot implicitly restore the candidate.
    def self.revoke(plan:, candidate_id:, expected_candidate_digest:, actor_id:, source_digest:, base_revision:, revision_digest:)
      retained = current_candidate!(plan, candidate_id, expected_candidate_digest, actor_id)
      event = lifecycle_event("revoke", candidate_id, retained, actor_id, source_digest, base_revision, revision_digest)
      plan.merge("commercial_candidates" => plan.fetch("commercial_candidates").except(candidate_id),
        "commercial_candidate_revocations" => plan.fetch("commercial_candidate_revocations", {}).merge(
          candidate_id => event.merge("digest" => Plan.digest(event))))
    rescue AdaptivePlan::Invalid, KeyError, TypeError, ArgumentError, NoMethodError => error
      raise Invalid, error.message
    end

    # Shared integrity proof for lifecycle commands and read-only handoff.
    def self.retention_valid?(plan, id, retained, actor_id)
      return false if plan.fetch("commercial_candidate_revocations", {}).key?(id)
      review = plan.fetch("commercial_reviews").fetch(retained.fetch("review_request_digest"))
      candidate = retained.fetch("candidate")
      digest = retained.fetch("candidate_digest")
      group = retained.fetch("group")
      decision = review.fetch("decisions").fetch(id)
      return false unless review.fetch("actor_id") == actor_id && review.fetch("version") == VERSION &&
        KINDS.fetch(review.fetch("operation")).include?(group) &&
        retained.values_at("source_digest", "base_revision", "revision_digest") ==
          review.values_at("source_digest", "base_revision", "revision_digest") &&
        retained.fetch("state") == "private_reviewed_candidate" && retained.fetch("publication_allowed") == false &&
        candidate.fetch("id") == id && candidate.fetch("visibility") == "private" &&
        candidate.fetch("publication_allowed") == false && Plan.digest(candidate) == digest
      unless retained.key?("replacement_event_digest")
        return decision.values_at("decision", "outcome", "candidate_digest") == ["accept", "retained", digest]
      end
      key = retained.fetch("replacement_event_digest")
      event = plan.fetch("commercial_candidate_replacements").fetch(key)
      decision.values_at("decision", "outcome", "candidate_digest") == ["accept", "existing_preserved", digest] &&
        Plan.digest(event) == key &&
        event.values_at("action", "candidate_id", "group", "actor_id", "replacement_digest", "replacement_review_request_digest") ==
          ["replace", id, group, actor_id, digest, retained.fetch("review_request_digest")] &&
        event.fetch("previous_candidate_digest") != digest &&
        event.fetch("source_digest") == retained.fetch("source_digest")
    rescue KeyError, TypeError, ArgumentError, NoMethodError
      false
    end

    def self.current_candidate!(plan, id, digest, actor_id)
      AdaptivePlan.progress(plan)
      retained = plan.fetch("commercial_candidates", {}).fetch(id)
      unless retained.fetch("candidate_digest") == digest && retention_valid?(plan, id, retained, actor_id)
        raise Invalid, "Commercial candidate changed or is not active"
      end
      retained
    end
    private_class_method :current_candidate!

    def self.lifecycle_event(action, id, retained, actor_id, source_digest, base_revision, revision_digest)
      unless actor_id.is_a?(Integer) && actor_id.positive? && base_revision.is_a?(Integer) && base_revision.positive? &&
          [source_digest, revision_digest].all? { |value| value.is_a?(String) && Quality::SHA.match?(value) }
        raise Invalid, "Explicit lifecycle decision requires current revision"
      end
      { "version" => "professional_commercial_lifecycle_v1", "action" => action, "candidate_id" => id,
        "group" => retained.fetch("group"), "actor_id" => actor_id, "source_digest" => source_digest,
        "base_revision" => base_revision, "revision_digest" => revision_digest,
        "previous_candidate_digest" => retained.fetch("candidate_digest"),
        "previous_review_request_digest" => retained.fetch("review_request_digest"),
        "previous_replacement_event_digest" => retained["replacement_event_digest"] }
    end
    private_class_method :lifecycle_event
  end
end
