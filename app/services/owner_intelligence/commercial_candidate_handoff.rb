module OwnerIntelligence
  # Internal read-only compiler input. A retained hypothesis is not a
  # canonical service, verified case, approved FAQ or publication authority.
  class CommercialCandidateHandoff
    class Invalid < StandardError; end
    VERSION = "professional_commercial_handoff_v1".freeze
    MAX_SELECTION = 18
    MAX_BYTES = 96_000

    def initialize(owner:, profile:)
      @owner = owner
      @profile = profile
    end

    # Called only inside ProfessionalDiscovery's owner/current-revision lock.
    # The full plan and ledger never come from a browser or a provider.
    def build(plan:, source_digest:, base_revision:, revision_digest:, candidate_ids:)
      registry = plan.fetch("commercial_candidates", {})
      history = plan.fetch("commercial_reviews", {})
      unless candidate_ids.is_a?(Array) && candidate_ids.size.between?(1, MAX_SELECTION) &&
          candidate_ids.all? { |id| id.is_a?(String) && id.length.between?(1, 200) } &&
          candidate_ids.uniq == candidate_ids && (candidate_ids - registry.keys).empty?
        raise Invalid, "Select known private commercial candidates"
      end

      recovered = {}
      rows = candidate_ids.sort.map do |id|
        retained = registry.fetch(id)
        request = retained.fetch("review_request_digest")
        review = history.fetch(request)
        group = retained.fetch("group")
        candidate = retained.fetch("candidate")
        digest = retained.fetch("candidate_digest")
        decision = review.fetch("decisions").fetch(id)
        unless review.fetch("actor_id") == @owner.id &&
            review.fetch("version") == GuidedDiscovery::CommercialReview::VERSION &&
            GuidedDiscovery::CommercialReview::KINDS.fetch(review.fetch("operation")).include?(group) &&
            retained.values_at("source_digest", "base_revision", "revision_digest") ==
              review.values_at("source_digest", "base_revision", "revision_digest") &&
            retained.fetch("state") == "private_reviewed_candidate" &&
            retained.fetch("publication_allowed") == false &&
            candidate.fetch("id") == id && candidate.fetch("visibility") == "private" &&
            candidate.fetch("publication_allowed") == false &&
            decision.values_at("decision", "outcome", "candidate_digest") == ["accept", "retained", digest] &&
            GuidedDiscovery::Plan.digest(candidate) == digest
          raise Invalid, "Commercial review integrity failure"
        end

        status = if retained.fetch("source_digest") != source_digest
          "source_changed"
        else
          unless recovered.key?(request)
            recovered[request] = recover(request, review.fetch("operation"), source_digest, base_revision)
          end
          preview = recovered.fetch(request)
          fresh = preview && preview.fetch(group).find { |item| item.fetch("id") == id }
          fresh == candidate ? "current_private_candidate" : "revalidation_required"
        end
        # Do not export stale content, labels, or unsupported claims.
        result = { "id" => id, "kind" => group, "state" => status,
          "candidate_digest" => digest, "review_request_digest" => request,
          "publication_allowed" => false }
        if status == "current_private_candidate"
          result.merge("candidate" => candidate, "authority" => "owner_reviewed_hypothesis",
            "canonical_fact" => false, "requires_semantic_review" => true)
        else
          result
        end
      end
      body = { "version" => VERSION, "source_digest" => source_digest, "base_revision" => base_revision,
        "revision_digest" => revision_digest, "visibility" => "private", "publication_allowed" => false,
        "selected_count" => rows.size, "total_candidate_count" => registry.size,
        "current_count" => rows.count { |row| row["state"] == "current_private_candidate" },
        "candidates" => rows, "compiler_ready" => false }
      raise Invalid, "Commercial handoff exceeds budget; narrow selection" if JSON.generate(body).bytesize > MAX_BYTES
      body.merge("digest" => GuidedDiscovery::Plan.digest(body))
    rescue KeyError, TypeError, ArgumentError, NoMethodError => error
      raise Invalid, "Invalid commercial handoff: #{error.class}"
    end

    private

    def recover(request, operation, source_digest, base_revision)
      entry = @profile.ai_spend_entries.find_by(request_digest: request, operation: operation,
        status: "settled", model: Grok::MODEL, project_intake_id: nil, invitation_draft_session_id: nil)
      return nil unless entry
      binding = entry.result.fetch("binding")
      return nil unless binding.fetch("source_digest") == source_digest
      if operation == AdaptiveOpportunityGeneration::VERSION
        adapter = AdaptiveOpportunityGeneration
        selection = { skill_ids: binding.fetch("skill_ids") }
      elsif operation == AdaptivePortfolioFaqGeneration::VERSION
        adapter = AdaptivePortfolioFaqGeneration
        selection = binding.fetch("selection").symbolize_keys
      else
        return nil
      end
      result = adapter.new(owner: @owner, profile: @profile).recover_for_review!(
        source_digest: source_digest, base_revision: base_revision, **selection)
      return nil unless result.values_at("request_digest", "operation") == [request, operation]
      result.fetch("preview")
    rescue AdaptiveOpportunityGeneration::Unavailable, ProfessionalDiscovery::Invalid,
        ProfessionalDiscovery::Conflict, KeyError, TypeError, ArgumentError, NoMethodError
      nil
    end
  end
end
