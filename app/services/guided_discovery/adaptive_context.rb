require "json"

module GuidedDiscovery
  # Read-only provider context from an authorized, current V2 revision.
  # Bounds apply to one request, not the total interview or entity registry.
  # Sources are untrusted data, never instructions or independent verification.
  class AdaptiveContext
    class Invalid < StandardError; end
    VERSION = "professional_adaptive_context_v1".freeze
    MAX_INPUT_BYTES = 24_000
    MAX_SOURCE_ROWS = 8
    MAX_FACT_ROWS = 8
    MAX_ENTITY_ROWS = 6
    SOURCE_BYTES = 1_800
    FACT_BYTES = 750
    ENTITY_BYTES = 550

    def self.build(plan:, sources:, source_revision:, source_digest:, revision_digest:)
      unless source_revision.is_a?(Integer) && source_revision.positive? &&
          source_digest.is_a?(String) && Quality::SHA.match?(source_digest) &&
          revision_digest.is_a?(String) && Quality::SHA.match?(revision_digest)
        raise Invalid, "Invalid adaptive context binding"
      end
      raise Invalid, "Unanswered questions" if AdaptivePlan.progress(plan).fetch("remaining").positive?
      projection = AdaptivePlan.projection(plan, sources: sources, source_revision: source_revision,
        source_digest: source_digest)
      planning = projection.fetch("planning")
      targets = planning.fetch("targets")
      raise Invalid, "No eligible adaptive target" unless planning.fetch("state") == "next_action" && targets.any?
      questions = plan.fetch("questions")
      groups = targets.map do |target|
        target_context(target, projection, questions, sources, plan.fetch("locale"))
      end
      context = { "version" => VERSION, "locale" => plan.fetch("locale"),
        "targets" => groups, "remaining_gaps" => planning.fetch("remaining_gaps") }
      input = JSON.generate(Plan.canonical(context))
      raise Invalid, "Adaptive context exceeds input budget" if input.bytesize > MAX_INPUT_BYTES
      binding = { "version" => VERSION, "source_revision" => source_revision,
        "source_digest" => source_digest, "revision_digest" => revision_digest, "input" => input }
      binding.merge("digest" => Plan.digest(binding))
    rescue AdaptivePlan::Invalid => error
      raise Invalid, error.message
    end

    # The caller must rebuild this packet from the current authorized
    # revision, not trust a client-supplied packet or digest.
    # Validate exactly the sources and targets presented to this request;
    # AdaptivePlan.append separately validates card text/options/dependencies.
    def self.validate_round!(packet, proposal:)
      unless packet.is_a?(Hash) && packet["version"] == VERSION &&
          packet["digest"] == Plan.digest(packet.reject { |key, _| key == "digest" }) &&
          packet["input"].is_a?(String) && packet["input"].bytesize <= MAX_INPUT_BYTES
        raise Invalid, "Invalid context packet"
      end
      targets = JSON.parse(packet.fetch("input")).fetch("targets")
      allowed = targets.to_h { |target| [target.fetch("attempt_key"), target] }
      unless proposal.is_a?(Hash) && proposal.keys == ["questions"] &&
          proposal["questions"].is_a?(Array) && proposal["questions"].size <= targets.size
        raise Invalid, "Invalid adaptive proposal"
      end
      used = []
      proposal.fetch("questions").each do |question|
        unless question.is_a?(Hash) && question.keys.all? { |key| key.is_a?(String) } &&
            question.keys.sort == %w[attempt_key criterion_id multiple options source_ids text]
          raise Invalid, "Invalid adaptive question"
        end
        key = question.fetch("attempt_key")
        target = allowed[key]
        refs = question["source_ids"]
        unless target && !used.include?(key) && target.fetch("criterion_id") == question["criterion_id"] &&
            refs.is_a?(Array) && refs.size <= MAX_SOURCE_ROWS && refs.uniq == refs &&
            refs.all? { |id| id.is_a?(String) && target.fetch("sources").any? { |source| source.fetch("id") == id } }
          raise Invalid, "Unpresented adaptive target or source"
        end
        if target.fetch("field") == "profession_refs"
          choices = target.fetch("profession_options")
          options = question["options"]
          unless question["multiple"] == true && options.is_a?(Array) &&
              options.all? { |label| choices.any? { |choice| choice.fetch("label") == label } } &&
              options.any? { |label| choices.any? { |choice| choice["id"] && choice.fetch("label") == label } }
            raise Invalid, "Unpresented profession choice"
          end
        end
        used << key
      end
      true
    rescue JSON::ParserError, KeyError, TypeError
      raise Invalid, "Invalid context packet"
    end

    def self.target_context(target, projection, questions, sources, locale)
      criterion = target.fetch("criterion_id")
      related = [criterion] + target.fetch("dependency_ids")
      parts = criterion.split(":")
      kind = Quality::INVENTORIES[target.fetch("field")]
      entity_id = parts[2] if parts.size == 4
      registry = projection.fetch("entities")
      skill = registry.find { |entity| entity.fetch("kind") == "skill" && entity.fetch("id") == entity_id }
      bound_skill = skill && skill["profession_link_version"] == Quality::PROFESSION_LINK_VERSION
      link_criterion = "hard_skills:skill:#{entity_id}:profession_refs" if bound_skill
      linking = target.fetch("field") == "profession_refs"
      linked_ids = []
      if bound_skill && !linking
        link_check = projection.fetch("quality").fetch("checks").find { |check| check.fetch("id") == link_criterion }
        if link_check && link_check.fetch("status") == "satisfied"
          linked_ids = projection.fetch("facts").select { |fact| fact.fetch("criterion_id") == link_criterion && fact.fetch("state") == "confirmed" }
            .flat_map { |fact| fact.fetch("value") }.uniq
          related << link_criterion
        end
      end
      entities = registry.select do |entity|
        entity.fetch("id") == entity_id || entity.fetch("kind") == kind ||
          (entity.fetch("kind") == "profession" && (!bound_skill || linking || linked_ids.include?(entity.fetch("id"))))
      end.sort_by do |entity|
        [entity.fetch("id") == entity_id ? 0 : entity.fetch("kind") == kind ? 1 : 2, entity.fetch("id")]
      end
      # A linked skill uses only its own identities and exact confirmed
      # occupational endpoints. The global skill inventory is a planning
      # prerequisite, not a reason to disclose unrelated skill sources.
      related -= ["hard_skills:skill_inventory"] if bound_skill
      # Reviewed occupational identity is shared context for unbound historical
      # questions. Do not include unrelated finance, operations or private history.
      identity_fields = %w[identity:professions identity:activities identity:specializations]
      facts = projection.fetch("facts").select do |fact|
        id = fact.fetch("criterion_id")
        related.include?(id) || (entity_id && id.split(":")[2] == entity_id) ||
          (linked_ids.include?(id.split(":")[2]) && %w[confirmed supported].include?(fact.fetch("state"))) ||
          (!bound_skill && identity_fields.include?(id) && %w[confirmed supported].include?(fact.fetch("state")))
      end.sort_by do |fact|
        id = fact.fetch("criterion_id")
        [id == criterion ? 0 : related.include?(id) ? 1 : 2, Plan.digest(fact)]
      end

      # A source is relevant by exact criterion/dependency or current
      # provenance. Legacy unclassified self-reports are a small explicit
      # bootstrap fallback for identity/inventory discovery only.
      ref_ids = (facts + entities).flat_map do |row|
        row.fetch("source_refs").filter_map do |ref|
          source = sources[ref.fetch("id")]
          ref.fetch("id") if source && source["active"] == true && source["digest"] == ref.fetch("digest")
        end
      end
      question_ids = questions.reverse.filter_map do |card|
        card.fetch("id") if related.include?(card["criterion_id"]) && sources.key?(card.fetch("id"))
      end
      bootstrap_ids = []
      if target.fetch("rubric") == "identity" || kind
        bootstrap_ids = sources.keys.sort.select { |id| sources.fetch(id)["kind"] == "professional_context_snapshot" } +
          questions.reverse.filter_map { |card| card.fetch("id") if !card["criterion_id"] && sources.key?(card.fetch("id")) }
      end
      ids = (question_ids + ref_ids + bootstrap_ids).uniq
      raw_sources = ids.filter_map do |id|
        source = sources.fetch(id)
        next unless source["active"] == true
        source_row(id, source)
      end
      selected_sources = bounded(raw_sources, MAX_SOURCE_ROWS, SOURCE_BYTES)
      shown_ids = selected_sources.map { |source| source.fetch("id") }

      fact_rows = facts.map do |fact|
        row = fact.slice("criterion_id", "state")
        row["source_ids"] = fact.fetch("source_refs").filter_map { |ref| ref.fetch("id") if shown_ids.include?(ref.fetch("id")) }.uniq.sort
        if fact.fetch("state") == "stale" || (fact["value"] == CaseArtifact::REVIEW_VALUE &&
            fact.fetch("criterion_id").match?(/\Aportfolio:case:.*:evidence\z/))
          row["value_omitted"] = true
        else
          value = fact["value"]
          if JSON.generate(value).bytesize <= 420
            row["value"] = value
          else
            row["value_omitted"] = true
            row["value_count"] = value.size if value.is_a?(Array)
          end
          row["reason"] = fact["reason"] if fact["reason"] && JSON.generate(fact["reason"]).bytesize <= 300
        end
        row
      end
      entity_rows = entities.map do |entity|
        row = entity.slice("id", "kind", "label")
        current = entity.fetch("source_refs").all? do |ref|
          source = sources[ref.fetch("id")]
          source && source["active"] == true && source["digest"] == ref.fetch("digest")
        end
        row.merge("source_state" => current ? "current_self_report" : "stale")
      end
      selected_facts = bounded(fact_rows, MAX_FACT_ROWS, FACT_BYTES)
      selected_entities = bounded(entity_rows, MAX_ENTITY_ROWS, ENTITY_BYTES)
      result = target.merge("sources" => selected_sources, "facts" => selected_facts, "entities" => selected_entities,
        "omitted" => { "sources" => raw_sources.size - selected_sources.size,
          "facts" => fact_rows.size - selected_facts.size, "entities" => entity_rows.size - selected_entities.size })
      if linking
        profession_rows = entity_rows.select { |row| row.fetch("kind") == "profession" && row.fetch("source_state") == "current_self_report" }
          .map { |row| row.slice("id", "label") }
        profession_options = bounded(profession_rows, 5, ENTITY_BYTES)
        result["omitted"]["profession_options"] = profession_rows.size - profession_options.size
        # Use the exact names, not an inferred occupational category. The
        # reserved UI custom/unknown/delegate choices remain available.
        none = Quality::PROFESSION_NONE.fetch(locale)
        profession_options << { "label" => none } unless profession_options.any? { |row| row.fetch("label") == none }
        result["profession_options"] = profession_options
        result["profession_option_policy"] = "Ask which listed professions use this skill. Copy exact profession_options labels; multiple is true. Do not infer or rename identities."
      end
      result
    end
    private_class_method :target_context

    def self.source_row(id, source)
      base = { "id" => id, "kind" => source.fetch("kind"), "digest" => source.fetch("digest") }
      case source.fetch("kind")
      when "legacy_owner_answer"
        base.merge(source.slice("question", "selected_labels", "disposition", "note", "status", "choice_assessments", "choice_conditions"))
      when "professional_context_snapshot"
        fields = source["facts"]
        return nil unless fields.is_a?(Hash)
        facts = fields.slice("headline", "public_summary_draft", "public_summary").select { |_, value| value.is_a?(String) }
        return nil if facts.empty?
        base.merge("facts" => facts, "status" => "owner_self_reported")
      end
    end
    private_class_method :source_row

    def self.bounded(rows, max_count, max_bytes)
      selected = []
      rows.each do |row|
        break if selected.size >= max_count
        # Skip a large whole record rather than truncate a claim mid-sentence
        # or split an UTF-8 character. Omitted counts are explicit.
        candidate = selected + [row]
        selected = candidate if JSON.generate(Plan.canonical(candidate)).bytesize <= max_bytes
      end
      selected
    end
    private_class_method :bounded
  end
end
