module GuidedDiscovery
  # Review of already settled, revalidated private hypotheses. Accepted
  # candidates are not owner evidence, an approved service or a publication.
  # Never overwrite a prior candidate, canonical fact or manual edit.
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
  end
end
