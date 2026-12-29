require "json"

module GuidedDiscovery
  # Pure server-side candidate/review protocol. Provider-supplied values
  # remain proposals until the trusted owner command supplies an explicit
  # decision. A reviewed projection is not a persisted or published profile.
  class EvidenceReview
    class Invalid < StandardError; end
    VERSION = "professional_evidence_review_v1".freeze
    MAX_BATCH = 24
    MAX_REFS = 8
    STATES = %w[confirmed supported excluded quote_only not_applicable unknown delegated].freeze
    SOURCE_KINDS = %w[legacy_owner_answer professional_context_snapshot owner_answer artifact].freeze
    EMPTY_VALUE = %w[excluded quote_only not_applicable unknown delegated].freeze
    DISPOSITIONS = %w[excluded quote_only not_applicable].freeze
    VALIDATION_ID = "internal-predicate-check".freeze

    def self.prepare(entities:, candidates:, sources:, source_revision:, source_digest:, revision_digest:)
      unless source_revision.is_a?(Integer) && source_revision.positive? &&
          sha?(source_digest) && sha?(revision_digest) && sources.is_a?(Hash) &&
          entities.is_a?(Array) && candidates.is_a?(Array) && candidates.size <= MAX_BATCH
        raise Invalid, "Invalid evidence binding"
      end
      raise Invalid, "Reserved source identity" if sources.key?(VALIDATION_ID)
      # Entities are a trusted server projection; do not infer or activate
      # entities from the provider's fact candidate batch.
      entities = entities.map { |entity| Plan.canonical(entity) }.uniq.sort_by { |entity| JSON.generate(entity) }
      criteria = Quality.evaluate(entities: entities, facts: [], sources: {},
        source_revision: source_revision, source_digest: source_digest)
      allowed = criteria.fetch("checks").to_h { |check| [check.fetch("id"), check] }
      rows = candidates.map do |candidate|
        validate_candidate!(candidate, allowed, sources)
        refs = candidate.fetch("source_ids").sort.map do |id|
          { "id" => id, "digest" => sources.fetch(id).fetch("digest") }
        end
        profession_bindings = nil
        if candidate.fetch("criterion_id").end_with?(":profession_refs") && candidate.fetch("proposed_state") == "confirmed"
          # The relation's own answer and both current endpoints are exact
          # provenance. An identity rebind must not silently revive a link.
          value = candidate.fetch("value")
          unless value.is_a?(Array) && value.any?
            raise Invalid, "Invalid profession relation"
          end
          skill_id = candidate.fetch("criterion_id").split(":")[2]
          endpoints = [["skill", skill_id]] + value.map { |id| ["profession", id] }
          profession_bindings = endpoints.map do |kind, id|
            entity = entities.find { |item| item["kind"] == kind && item["id"] == id }
            unless entity && entity.fetch("source_refs", []).any?
              raise Invalid, "Invalid profession relation"
            end
            entity.fetch("source_refs").each do |ref|
              unless source_valid?(sources[ref.fetch("id")]) && sources.fetch(ref.fetch("id")).fetch("digest") == ref.fetch("digest")
                raise Invalid, "Profession relation source changed"
              end
              refs << ref
            end
            entity.slice("id", "kind", "source_refs")
          end.sort_by { |entity| entity.fetch("id") }
          refs = refs.uniq.sort_by { |ref| ref.fetch("id") }
        end
        row = { "criterion_id" => candidate.fetch("criterion_id"),
          "proposed_state" => candidate.fetch("proposed_state"),
          "value" => Plan.canonical(candidate.fetch("value")),
          "reason" => candidate.fetch("reason"), "source_refs" => refs }
        row["profession_bindings"] = profession_bindings if profession_bindings
        validate_predicate!(row, entities, sources, source_revision, source_digest)
        row.merge("id" => "F-#{Plan.digest([VERSION, row])}")
      end.uniq.sort_by { |row| row.fetch("id") }
      draft = { "version" => VERSION, "source_revision" => source_revision,
        "source_digest" => source_digest, "revision_digest" => revision_digest,
        "entities" => entities, "candidates" => rows }
      draft.merge("digest" => Plan.digest(draft))
    rescue Quality::Invalid => error
      raise Invalid, error.message
    end

    # A trusted server must rebuild the exact draft from current authorized
    # sources before calling review. The digest is an integrity binding, not
    # a signature, access token or authorization to accept browser objects.
    def self.review(draft:, sources:, expected_digest:, actor_id:, decisions:)
      unless actor_id.is_a?(Integer) && actor_id.positive? && decisions.is_a?(Hash) &&
          decisions.any? && decisions.values.all? { |value| %w[accept reject].include?(value) }
        raise Invalid, "Explicit evidence review required"
      end
      project(draft, sources, expected_digest, actor_id, decisions)
    end

    def self.preview(draft:, sources:)
      project(draft, sources, draft.fetch("digest"), nil, {})
    end

    def self.project(draft, sources, expected_digest, actor_id, decisions)
      unless draft.is_a?(Hash) && draft["version"] == VERSION &&
          sha?(expected_digest) && draft["digest"] == expected_digest &&
          Plan.digest(draft.reject { |key, _| key == "digest" }) == expected_digest &&
          sources.is_a?(Hash)
        raise Invalid, "Evidence draft changed"
      end
      candidates = draft.fetch("candidates")
      ids = candidates.map { |candidate| candidate.fetch("id") }
      raise Invalid, "Unknown review candidate" unless (decisions.keys - ids).empty?
      projection_sources = {}
      facts = candidates.filter_map do |candidate|
        refs = candidate.fetch("source_refs")
        refs.each do |ref|
          id = ref.fetch("id")
          source = sources[id]
          unless source_valid?(source) && source.fetch("digest") == ref.fetch("digest")
            raise Invalid, "Evidence source changed"
          end
          projection_sources[id] = source.slice("kind", "digest", "active", "private_case_id", "manual_case_id", "manual_case_values")
        end
        decision = decisions[candidate.fetch("id")]
        next if decision == "reject"
        state = "proposed"
        if decision == "accept"
          state = candidate.fetch("proposed_state")
          review_digest = Plan.digest([VERSION, expected_digest, actor_id, candidate.fetch("id"), decision])
          review_id = "R-#{review_digest}"
          raise Invalid, "Conflicting review identity" if sources.key?(review_id)
          projection_sources[review_id] = { "kind" => "owner_review", "digest" => review_digest, "active" => true }
          refs = refs + [{ "id" => review_id, "digest" => review_digest }]
        end
        fact = { "criterion_id" => candidate.fetch("criterion_id"), "state" => state,
          "value" => candidate.fetch("value"), "reason" => candidate.fetch("reason"),
          "source_refs" => refs }
        fact["profession_bindings"] = candidate.fetch("profession_bindings") if candidate.key?("profession_bindings")
        fact
      end
      quality = Quality.evaluate(entities: draft.fetch("entities"), facts: facts,
        sources: projection_sources, source_revision: draft.fetch("source_revision"),
        source_digest: draft.fetch("source_digest"))
      result = { "version" => VERSION, "draft_digest" => expected_digest,
        "source_revision" => draft.fetch("source_revision"), "source_digest" => draft.fetch("source_digest"),
        "revision_digest" => draft.fetch("revision_digest"), "actor_id" => actor_id,
        "decisions" => Plan.canonical(decisions), "entities" => draft.fetch("entities"),
        "facts" => facts, "sources" => projection_sources, "quality" => quality }
      result.merge("digest" => Plan.digest(result))
    end
    private_class_method :project

    def self.validate_candidate!(candidate, allowed, sources)
      unless candidate.is_a?(Hash) && candidate.keys.all? { |key| key.is_a?(String) } && candidate.keys.sort == %w[criterion_id proposed_state reason source_ids value] &&
          allowed.key?(candidate["criterion_id"]) && STATES.include?(candidate["proposed_state"]) &&
          candidate["source_ids"].is_a?(Array) && candidate["source_ids"].size.between?(1, MAX_REFS) &&
          candidate["source_ids"].uniq == candidate["source_ids"] &&
          candidate["source_ids"].all? { |id| id.is_a?(String) && source_valid?(sources[id]) } &&
          (candidate["reason"].nil? || bounded_text?(candidate["reason"], 300)) &&
          valid_json_value?(candidate["value"], inventory: Quality::INVENTORIES.key?(allowed.fetch(candidate["criterion_id"]).fetch("field")))
        raise Invalid, "Invalid typed candidate"
      end
      state = candidate.fetch("proposed_state")
      manual = candidate.fetch("source_ids").map { |id| sources.fetch(id) }.select { |source| source.key?("manual_case_id") }
      if manual.any? && (candidate.fetch("source_ids").size != 1 ||
          !CaseDeclaration.matches_fact?(manual.sole, criterion: candidate.fetch("criterion_id"),
            state: state, value: candidate.fetch("value"), reason: candidate.fetch("reason")))
        raise Invalid, "Case declaration is scoped to its exact owner-authored fact"
      end
      private_cases = candidate.fetch("source_ids").filter_map { |id| sources.fetch(id)["private_case_id"] }
      if private_cases.any? && (private_cases.size != 1 || candidate.fetch("source_ids").size != 1 ||
          candidate.fetch("criterion_id") != "portfolio:case:#{private_cases.sole}:evidence" || state != "supported" ||
          candidate.fetch("value") != CaseArtifact::REVIEW_VALUE || candidate["reason"].present?)
        raise Invalid, "Private artifact is scoped to its exact case evidence"
      end
      raise Invalid, "Disposition cannot assert a value" if EMPTY_VALUE.include?(state) && !candidate["value"].nil?
      raise Invalid, "Disposition requires a reason" if DISPOSITIONS.include?(state) && !candidate["reason"]
      # An unresolved answer cannot assert a fact or commercial agreement.
      # Discussion is pending client agreement, not delegation or exclusion.
      dispositions = candidate.fetch("source_ids").map { |id| sources.fetch(id)["disposition"] }
      unresolved = (dispositions & Plan::UNRESOLVED).any?
      if (!%w[unknown delegated].include?(state) && unresolved) ||
          ((dispositions & Plan::PENDING_AGREEMENT).any? && state != "unknown")
        raise Invalid, "Unresolved answer cannot support a declaration"
      end
    end
    private_class_method :validate_candidate!

    def self.skill_evidence_criterion?(criterion_id)
      criterion_id.is_a?(String) && /\Ahard_skills:skill:[a-zA-Z0-9_-]+:evidence\z/.match?(criterion_id)
    end

    def self.validate_predicate!(row, entities, sources, revision, digest)
      # Exercise the existing Quality predicate with an isolated hypothetical
      # review marker. Never return this marker or use its score as authority.
      # This avoids duplicating the typed criterion/value/disposition rules.
      state = row.fetch("proposed_state")
      validation = sources.merge(VALIDATION_ID => { "kind" => "owner_review", "digest" => digest, "active" => true })
      fact = row.slice("criterion_id", "value", "reason", "profession_bindings").merge("state" => state,
        "source_refs" => row.fetch("source_refs") + [{ "id" => VALIDATION_ID, "digest" => digest }])
      result = Quality.evaluate(entities: entities, facts: [fact], sources: validation,
        source_revision: revision, source_digest: digest)
      status = result.fetch("checks").find { |check| check.fetch("id") == row.fetch("criterion_id") }.fetch("status")
      # A concrete owner-reported example is worth retaining even when it
      # lacks independent artifact support. It remains an unsupported gap,
      # not a verified competency or a satisfied criterion.
      self_reported_example = status == "unsupported" && state == "confirmed" &&
        skill_evidence_criterion?(row.fetch("criterion_id")) &&
        row.fetch("source_refs").any? { |ref| exact_owner_example?(sources.fetch(ref.fetch("id")), row.fetch("value")) }
      unless %w[satisfied not_applicable unknown delegated].include?(status) || self_reported_example
        raise Invalid, "Candidate does not satisfy typed predicate"
      end
    end
    private_class_method :validate_predicate!

    def self.exact_owner_example?(source, value)
      %w[legacy_owner_answer owner_answer].include?(source.fetch("kind")) &&
        (Array(source["selected_labels"]) + [source["note"]]).any? { |text| text.is_a?(String) && text.strip == value }
    end
    private_class_method :exact_owner_example?

    def self.source_valid?(source)
      source.is_a?(Hash) && SOURCE_KINDS.include?(source["kind"]) &&
        source["active"] == true && sha?(source["digest"])
    end
    private_class_method :source_valid?

    def self.sha?(value)
      value.is_a?(String) && Quality::SHA.match?(value)
    end
    private_class_method :sha?

    def self.bounded_text?(value, maximum)
      value.is_a?(String) && value.valid_encoding? && !value.strip.empty? &&
        value.length <= maximum && !value.match?(/[\u0000-\u001f\u007f]/)
    end
    private_class_method :bounded_text?

    def self.valid_json_value?(value, inventory: false)
      case value
      when NilClass then true
      when String then bounded_text?(value, 1000)
      when Array
        !value.empty? && value.all? { |item| bounded_text?(item, 180) } && (inventory || JSON.generate(value).bytesize <= 4096)
      when Hash
        value.keys.all? { |key| key.is_a?(String) } && value.keys.sort == %w[amount_minor currency unit] &&
          value["amount_minor"].is_a?(Integer) && value["amount_minor"] >= 0 && value["amount_minor"].bit_length <= 63 &&
          bounded_text?(value["currency"], 3) && bounded_text?(value["unit"], 32)
      else false
      end
    end
    private_class_method :valid_json_value?
  end
end
