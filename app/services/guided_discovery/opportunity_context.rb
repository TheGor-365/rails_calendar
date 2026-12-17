require "json"

module GuidedDiscovery
  # Bounded, private service hypotheses from reviewed V2 skills. This is an
  # internal provider protocol, not an operation authorization or an apply API.
  class OpportunityContext
    class Invalid < StandardError; end
    VERSION = "professional_service_opportunity_v1".freeze
    MAX_SKILLS = 6
    MAX_PROPOSALS = 6
    MAX_INPUT_BYTES = 24_000
    MAX_OUTPUT_BYTES = 24_000
    MAX_REFS = 48
    REQUIRED_SKILL_FIELDS = %w[level autonomy willingness].freeze
    TEXT_FIELDS = %w[client_problem outcome scope acceptance].freeze
    LIST_FIELDS = %w[prerequisites exclusions inputs deliverables].freeze
    FIELDS = (%w[label skill_ids criterion_ids] + TEXT_FIELDS + LIST_FIELDS).sort.freeze

    def self.build(plan:, sources:, source_revision:, source_digest:, revision_digest:, skill_ids:)
      unless valid_ids?(skill_ids, MAX_SKILLS) && source_revision.is_a?(Integer) && source_revision.positive? &&
          source_digest.is_a?(String) && Quality::SHA.match?(source_digest)
        raise Invalid, "Invalid opportunity scope"
      end
      assortment = Assortment.build(plan: plan, sources: sources, source_revision: source_revision,
        source_digest: source_digest, revision_digest: revision_digest)
      by_id = assortment.fetch("skills").index_by { |row| row.fetch("id") }
      skills = skill_ids.sort.map do |id|
        row = by_id[id]
        unless row && row.fetch("source_state") == "current" &&
            %w[direct conditional evaluate_first].include?(row.fetch("mode")) &&
            REQUIRED_SKILL_FIELDS.all? { |field| row.dig("facts", field, "status") == "satisfied" &&
              %w[confirmed supported].include?(row.dig("facts", field, "state")) }
          raise Invalid, "Opportunity requires reviewed current skill"
        end
        row
      end
      # Only relevant existing services enter this request. The full registry
      # remains available to server-side collision checks, never the provider.
      existing = assortment.fetch("services").select do |row|
        row.fetch("source_state") == "current" && (row.fetch("linked_skill_ids") & skill_ids).any?
      end
      context = { "version" => VERSION, "locale" => plan.fetch("locale"), "skills" => skills,
        "existing_services" => existing, "client_exclusions" => assortment.fetch("policy").fetch("client_fit:exclusions") }
      input = JSON.generate(Plan.canonical(context))
      raise Invalid, "Opportunity context exceeds input budget; choose narrower scope" if input.bytesize > MAX_INPUT_BYTES
      packet = { "version" => VERSION, "source_revision" => source_revision, "source_digest" => source_digest,
        "revision_digest" => revision_digest, "assortment_digest" => assortment.fetch("digest"),
        "skill_ids" => skill_ids.sort, "input" => input }
      packet.merge("digest" => Plan.digest(packet))
    rescue AdaptivePlan::Invalid, Quality::Invalid, AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    # Rebuild the trusted context, never accept a browser/provider packet.
    # Returned text is hypothetical scope for review, not typed owner facts.
    def self.preview(plan:, sources:, source_revision:, source_digest:, revision_digest:, skill_ids:, expected_digest:, proposal:)
      packet = build(plan: plan, sources: sources, source_revision: source_revision, source_digest: source_digest,
        revision_digest: revision_digest, skill_ids: skill_ids)
      unless expected_digest == packet.fetch("digest") && proposal.is_a?(Hash) && proposal.keys == ["services"] &&
          proposal["services"].is_a?(Array) && proposal["services"].size <= MAX_PROPOSALS
        raise Invalid, "Invalid opportunity result"
      end
      context = JSON.parse(packet.fetch("input"))
      skills = context.fetch("skills").index_by { |row| row.fetch("id") }
      existing = context.fetch("existing_services").index_by { |row| row.fetch("id") }
      registry = plan.fetch("entities").select { |row| row.fetch("kind") == "service" }
        .index_by { |row| normalized_label(row.fetch("label")) }
      seen = []
      rows = proposal.fetch("services").map do |raw|
        unless raw.is_a?(Hash) && raw.keys.all? { |key| key.is_a?(String) } && raw.keys.sort == FIELDS &&
            text?(raw["label"], 180) && valid_ids?(raw["skill_ids"], MAX_SKILLS) &&
            valid_ids?(raw["criterion_ids"], MAX_REFS) &&
            TEXT_FIELDS.all? { |field| text?(raw[field], 600) } &&
            LIST_FIELDS.all? { |field| raw[field].is_a?(Array) && raw[field].size <= 8 &&
              raw[field].all? { |value| text?(value, 240) } && raw[field].uniq == raw[field] } &&
            raw["deliverables"].any?
          raise Invalid, "Invalid service hypothesis"
        end
        name = normalized_label(raw.fetch("label"))
        raise Invalid, "Duplicate service hypothesis" if seen.include?(name)
        seen << name
        linked = raw.fetch("skill_ids").sort.map { |id| skills[id] || (raise Invalid, "Unpresented skill") }
        facts = linked.flat_map { |row| row.fetch("facts").values }
          .select { |fact| fact.fetch("status") == "satisfied" }.index_by { |fact| fact.fetch("criterion_id") }
        required = linked.flat_map do |row|
          REQUIRED_SKILL_FIELDS.map { |field| row.fetch("facts").fetch(field).fetch("criterion_id") }
        end
        ids = raw.fetch("criterion_ids").sort
        unless (ids - facts.keys).empty? && (required - ids).empty?
          raise Invalid, "Opportunity evidence outside presented scope"
        end
        refs = ids.flat_map { |id| facts.fetch(id).fetch("source_refs") }.uniq.sort_by { |ref| ref.fetch("id") }
        # A stale or unrelated existing identity is not a new service. Require
        # a focused review rather than silently replacing or duplicating it.
        match = registry[name]
        current = match && existing[match.fetch("id")]
        if match && (!current || %w[excluded stale].include?(current.fetch("mode")) ||
            (current.fetch("linked_skill_ids") - raw.fetch("skill_ids")).any?)
          raise Invalid, "Existing service requires separate review"
        end
        modes = linked.to_h { |row| [row.fetch("id"), row.fetch("mode")] }
        row = raw.merge("label" => raw.fetch("label").strip.gsub(/\s+/, " "),
          "skill_ids" => raw.fetch("skill_ids").sort, "criterion_ids" => ids,
          "source_refs" => refs, "skill_modes" => modes, "mode" => "evaluate_first",
          "state" => "proposed", "visibility" => "private", "publication_allowed" => false,
          "existing_service_id" => current&.fetch("id"), "existing_service" => current,
          "action" => current ? "review_existing" : "propose_new")
        row.merge("id" => "OP-#{Plan.digest([VERSION, name])}")
      end
      raise Invalid, "Opportunity result exceeds output budget" if JSON.generate(proposal).bytesize > MAX_OUTPUT_BYTES
      result = { "version" => VERSION, "packet_digest" => expected_digest, "visibility" => "private",
        "publication_allowed" => false, "state" => rows.empty? ? "no_change" : "review_required",
        "services" => rows.sort_by { |row| row.fetch("id") } }
      result.merge("digest" => Plan.digest(result))
    rescue JSON::ParserError, JSON::GeneratorError, KeyError, TypeError, ArgumentError => error
      raise Invalid, error.message
    end

    def self.valid_ids?(values, max)
      values.is_a?(Array) && values.size.between?(1, max) && values.uniq == values &&
        values.all? { |id| id.is_a?(String) && id.valid_encoding? && id.length <= 200 && !id.strip.empty? }
    end
    private_class_method :valid_ids?

    def self.text?(value, max)
      value.is_a?(String) && value.valid_encoding? && !value.strip.empty? && value.length <= max &&
        !value.match?(/[\u0000-\u001f\u007f]/)
    end
    private_class_method :text?

    def self.normalized_label(value)
      value.strip.gsub(/\s+/, " ").downcase
    end
    private_class_method :normalized_label
  end
end
