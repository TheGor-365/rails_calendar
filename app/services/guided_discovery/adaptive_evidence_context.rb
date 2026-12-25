require "json"

module GuidedDiscovery
  # One bounded extraction request from actual saved V2 answers. This is
  # not approval, independent evidence, or a new canonical fact store.
  class AdaptiveEvidenceContext
    class Invalid < StandardError
      # Only static protocol codes may leave the validation boundary.
      # Never persist exception messages or rejected provider values.
      REASON_CODES = {
        "Invalid extraction result" => "invalid_envelope",
        "Candidate outside presented answer scope" => "candidate_source_scope",
        "Inventory requires explicit entity review" => "inventory_requires_review",
        "Unpresented capability reference" => "unpresented_capability",
        "Unpresented profession reference" => "unpresented_profession",
        "Profession relation must match saved selections" => "profession_selection_mismatch",
        "Profession relation requires classified selections" => "profession_selection_required",
        "Profession choice source changed" => "profession_source_changed",
        "Entity outside presented inventory scope" => "entity_source_scope",
        "Invalid entity declaration" => "invalid_entity",
        "Invalid typed candidate" => "invalid_typed_candidate",
        "Disposition cannot assert a value" => "disposition_value",
        "Disposition requires a reason" => "disposition_reason",
        "Unresolved answer cannot support a declaration" => "unresolved_source",
        "Candidate does not satisfy typed predicate" => "typed_predicate"
      }.freeze

      def reason_code
        REASON_CODES.fetch(message, "validation_failed")
      end
    end
    VERSION = "professional_evidence_context_v1".freeze
    MAX_ANSWERS = 6
    MAX_INPUT_BYTES = 24_000
    MAX_ENTITY_REFS = 24

    def self.build(plan:, sources:, source_revision:, source_digest:, revision_digest:, question_ids:)
      unless source_revision.is_a?(Integer) && source_revision.positive? &&
          source_digest.is_a?(String) && Quality::SHA.match?(source_digest) &&
          revision_digest.is_a?(String) && Quality::SHA.match?(revision_digest) &&
          question_ids.is_a?(Array) && question_ids.size.between?(1, MAX_ANSWERS) &&
          question_ids.all? { |id| id.is_a?(String) } && question_ids.uniq == question_ids
        raise Invalid, "Invalid evidence extraction binding"
      end
      projection = AdaptivePlan.projection(plan, sources: sources, source_revision: source_revision,
        source_digest: source_digest)
      checks = projection.fetch("quality").fetch("checks").to_h { |check| [check.fetch("id"), check] }
      cards = plan.fetch("questions").to_h { |card| [card.fetch("id"), card] }
      answers = AdaptivePlan.legacy_sources(plan, source_digest: source_digest)
      entities = projection.fetch("entities")
      rows = question_ids.sort.map do |id|
        card = cards[id]
        source = answers[id]
        check = card && checks[card["criterion_id"]]
        unless source && sources[id] == source && check
          raise Invalid, "Only current classified saved answers may be extracted"
        end
        row = { "criterion_id" => check.fetch("id"), "field" => check.fetch("field"),
          "answer" => source.slice("id", "digest", "question", "selected_labels", "disposition", "note", "choice_assessments", "choice_conditions"),
          "inventory_kind" => Quality::INVENTORIES[check.fetch("field")] }
        parts = check.fetch("id").split(":")
        if parts.size == 4
          entity = entities.find { |item| item.fetch("id") == parts[2] && item.fetch("kind") == parts[1] }
          raise Invalid, "Target entity is no longer current" unless entity && current_entity?(entity, sources)
          row["entity"] = entity.slice("id", "kind", "label")
        end
        if check.fetch("field") == "profession_refs"
          selected_ids = AdaptivePlan.selected_profession_refs(plan, question_id: id, sources: sources)
          # Only the saved, exact selected identities are eligible positives.
          row["profession_refs"] = entities.select { |entity| selected_ids.include?(entity.fetch("id")) }
            .map { |entity| entity.slice("id", "label") }
        end
        if check.fetch("field") == "capability_refs"
          skills = entities.select { |entity| entity.fetch("kind") == "skill" && current_entity?(entity, sources) }
            .sort_by { |entity| entity.fetch("id") }
          row["skill_refs"] = skills.first(MAX_ENTITY_REFS).map { |entity| entity.slice("id", "label") }
          row["omitted_skill_refs"] = [skills.size - MAX_ENTITY_REFS, 0].max
        end
        row
      end
      input = JSON.generate(Plan.canonical("version" => VERSION, "locale" => plan.fetch("locale"),
        "answers" => rows))
      raise Invalid, "Evidence context exceeds input budget" if input.bytesize > MAX_INPUT_BYTES
      binding = { "version" => VERSION, "source_revision" => source_revision,
        "source_digest" => source_digest, "revision_digest" => revision_digest,
        "question_ids" => question_ids.sort, "input" => input }
      binding.merge("digest" => Plan.digest(binding))
    rescue AdaptivePlan::Invalid, AnswerSources::Invalid, Quality::Invalid => error
      raise Invalid, error.message
    end

    # The packet is rebuilt from the current trusted plan/source map, not
    # accepted from the browser. Returned entity proposals are NOT registered.
    # The existing evidence predicate owns typed validation and preview.
    def self.preview(plan:, sources:, source_revision:, source_digest:, revision_digest:, question_ids:,
        expected_digest:, proposal:)
      packet = build(plan: plan, sources: sources, source_revision: source_revision,
        source_digest: source_digest, revision_digest: revision_digest, question_ids: question_ids)
      unless expected_digest == packet.fetch("digest") && proposal.is_a?(Hash) &&
          proposal.keys.all? { |key| key.is_a?(String) } && proposal.keys.sort == %w[candidates entities] &&
          proposal["candidates"].is_a?(Array) && proposal["candidates"].size <= EvidenceReview::MAX_BATCH &&
          proposal["entities"].is_a?(Array) && proposal["entities"].size <= AdaptivePlan::MAX_ENTITY_BATCH
        raise Invalid, "Invalid extraction result"
      end
      rows = JSON.parse(packet.fetch("input")).fetch("answers").to_h { |row| [row.dig("answer", "id"), row] }
      proposal.fetch("candidates").each do |candidate|
        unless candidate.is_a?(Hash) && candidate["source_ids"].is_a?(Array) && candidate["source_ids"].any? &&
            candidate["source_ids"].all? { |id| rows[id] && rows[id]["criterion_id"] == candidate["criterion_id"] }
          raise Invalid, "Candidate outside presented answer scope"
        end
        relevant = candidate.fetch("source_ids").map { |id| rows.fetch(id) }
        # Inventory membership is a separate owner-reviewed decision over the
        # complete registry, never a partial provider-generated list of IDs.
        if relevant.any? { |row| row["inventory_kind"] } && !EvidenceReview::EMPTY_VALUE.include?(candidate["proposed_state"])
          raise Invalid, "Inventory requires explicit entity review"
        end
        if relevant.any? { |row| row["field"] == "profession_refs" } && candidate["proposed_state"] == "confirmed"
          allowed = relevant.flat_map { |row| row.fetch("profession_refs", []).map { |profession| profession.fetch("id") } }.uniq.sort
          unless allowed.any? && relevant.all? { |row| row.fetch("profession_refs", []).any? } &&
              candidate["value"].is_a?(Array) && candidate["value"].all? { |id| id.is_a?(String) } &&
              candidate["value"].sort == allowed
            raise Invalid, "Unpresented profession reference"
          end
        end
        if relevant.any? { |row| row["field"] == "capability_refs" } && candidate["value"].is_a?(Array)
          allowed = relevant.flat_map { |row| row.fetch("skill_refs", []).map { |skill| skill.fetch("id") } }.uniq
          raise Invalid, "Unpresented capability reference" unless (candidate["value"] - allowed).empty?
        end
      end
      declarations = proposal.fetch("entities")
      declarations.each do |entity|
        unless entity.is_a?(Hash) && entity["source_ids"].is_a?(Array) && entity["source_ids"].any? &&
            entity["source_ids"].all? { |id| rows[id] && rows[id]["inventory_kind"] == entity["kind"] }
          raise Invalid, "Entity outside presented inventory scope"
        end
      end
      # Exercise the existing register validator in memory only. Discard the
      # transformed plan; entity proposals cannot affect quality or planning.
      AdaptivePlan.register(plan, declarations: declarations, sources: sources) if declarations.any?
      draft = AdaptivePlan.draft(plan, candidates: proposal.fetch("candidates"), sources: sources,
        source_revision: source_revision, source_digest: source_digest, revision_digest: revision_digest)
      entity_proposals = declarations.map do |entity|
        refs = entity.fetch("source_ids").sort.map { |id| { "id" => id, "digest" => sources.fetch(id).fetch("digest") } }
        row = { "kind" => entity.fetch("kind"), "label" => entity.fetch("label").strip.gsub(/\s+/, " "),
          "source_refs" => refs }
        row.merge("id" => "P-#{Plan.digest([VERSION, row])}", "state" => "proposed")
      end.uniq.sort_by { |row| row.fetch("id") }
      result = { "version" => VERSION, "packet_digest" => expected_digest,
        "draft" => draft, "projection" => EvidenceReview.preview(draft: draft, sources: sources),
        "entity_proposals" => entity_proposals }
      result.merge("digest" => Plan.digest(result))
    rescue AdaptivePlan::Invalid, EvidenceReview::Invalid, AnswerSources::Invalid,
        JSON::ParserError, KeyError, TypeError, ArgumentError => error
      raise Invalid, error.message
    end

    def self.current_entity?(entity, sources)
      entity.fetch("source_refs").all? do |ref|
        source = sources[ref.fetch("id")]
        source && source["active"] == true && source["digest"] == ref.fetch("digest")
      end
    end
    private_class_method :current_entity?
  end
end
