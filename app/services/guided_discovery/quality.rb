require "digest"
require "json"

module GuidedDiscovery
  # Pure evaluation of a trusted server-built, owner-scoped evidence projection.
  # NOT a browser/provider input API; caller must authorize and normalize sources.
  class Quality
    class Invalid < StandardError; end
    VERSION = "professional_quality_v1".freeze
    # Opt-in on a new immutable entity registry revision. Unmarked historical
    # registries keep their exact rubric and paid context fingerprints.
    PROFESSION_LINK_VERSION = "profession_refs_v1".freeze
    CASE_DRAFT_VERSION = "case_draft_v1".freeze
    CASE_DRAFT_FIELDS = %w[case_problem case_solution case_methods].freeze
    PROFESSION_NONE = { "en" => "Not used in these professions", "ru" => "Не применяю в этих профессиях",
      "hy" => "Չեմ կիրառում այս մասնագիտություններում", "es" => "No lo uso en estas profesiones" }.freeze
    RUBRICS = {
      "identity" => %w[professions specializations activities experience],
      "hard_skills" => %w[skill_inventory],
      "soft_skills" => %w[communication collaboration negotiation feedback conflict reliability leadership],
      "methods" => %w[planning analysis estimation quality tools documentation risk learning],
      "portfolio" => %w[case_inventory evidence_policy sharing_rights],
      "services" => %w[outcomes service_inventory],
      "client_fit" => %w[segments industries exclusions channels languages],
      "operations" => %w[availability timezone capacity turnaround support revisions escalation],
      "finance" => %w[pricing minimum_order payment scope_change],
      "consultation" => %w[faq qualification handoff translation]
    }.transform_values { |keys| keys.freeze }.freeze
    ENTITY_FIELDS = {
      "profession" => ["identity", %w[specialization experience activities]],
      "skill" => ["hard_skills", %w[level autonomy complexity recency methods evidence limits willingness profession_refs]],
      "case" => ["portfolio", %w[contribution outcome evidence sharing_rights] + CASE_DRAFT_FIELDS],
      "service" => ["services", %w[outcome capability_refs scope exclusions prerequisites inputs deliverables acceptance pricing]]
    }.transform_values { |rubric, fields| [rubric.freeze, fields.freeze].freeze }.freeze
    CRITICAL = %w[professions skill_inventory evidence_policy sharing_rights service_inventory exclusions availability pricing payment handoff capability_refs acceptance profession_refs].freeze
    DISPOSITIONS = %w[evidence leadership case_inventory industries support revisions minimum_order exclusions limits willingness sharing_rights evidence_policy].freeze
    OPTIONAL_APPLICABILITY = %w[leadership industries negotiation translation support revisions minimum_order].freeze
    LIST_FIELDS = %w[professions specializations activities skill_inventory case_inventory service_inventory capability_refs profession_refs outcomes languages tools methods segments industries inputs deliverables case_methods].freeze
    INVENTORIES = { "professions" => "profession", "skill_inventory" => "skill", "case_inventory" => "case", "service_inventory" => "service" }.freeze
    LEVELS = %w[learning basic independent advanced specialist].freeze
    AUTONOMY = %w[independent ai_assisted evaluate_first supervised excluded].freeze
    WILLINGNESS = %w[actively_offer consider only_if_simple not_interested].freeze
    STATES = %w[proposed confirmed supported excluded quote_only unknown delegated contradictory stale not_applicable].freeze
    ID = /\A[a-zA-Z0-9_-]+\z/
    SHA = /\A[0-9a-f]{64}\z/

    # One version-aware rubric source for quality and private assortment.
    # An old entity must not gain a field or a changed paid input on read.
    def self.entity_fields(entity)
      rubric, fields = ENTITY_FIELDS.fetch(entity.fetch("kind"))
      if entity.fetch("kind") == "skill" && entity["profession_link_version"] != PROFESSION_LINK_VERSION
        fields = fields - ["profession_refs"]
      elsif entity.fetch("kind") == "case" && entity["case_draft_version"] != CASE_DRAFT_VERSION
        fields = fields - CASE_DRAFT_FIELDS
      end
      [rubric, fields]
    end

    def self.evaluate(entities:, facts:, sources:, source_revision:, source_digest:)
      new(entities, facts, sources, source_revision, source_digest).evaluate
    end

    def initialize(entities, facts, sources, revision, digest)
      raise Invalid, "Invalid revision binding" unless revision.is_a?(Integer) && revision >= 0 && digest.is_a?(String) && SHA.match?(digest)
      raise Invalid, "Invalid projection" unless entities.is_a?(Array) && facts.is_a?(Array) && sources.is_a?(Hash)
      @revision, @digest, @sources = revision, digest, sources
      @criteria = RUBRICS.flat_map { |rubric, fields| fields.map { |field| criterion(rubric, field) } }
      identities = {}
      entities.each do |entity|
        raise Invalid, "Invalid entity" unless entity.is_a?(Hash) && ENTITY_FIELDS.key?(entity["kind"]) && entity["id"].is_a?(String) && ID.match?(entity["id"])
        key = [entity.fetch("kind"), entity.fetch("id")]
        raise Invalid, "Conflicting entity" if identities.key?(key) && identities[key] != entity
        next if identities.key?(key)
        identities[key] = entity
        rubric, fields = self.class.entity_fields(entity)
        @criteria.concat(fields.map { |field| criterion(rubric, field, key) })
      end
      @identities = identities
      @entity_ids = identities.keys.group_by(&:first).transform_values { |keys| keys.map(&:last).sort }
      @criteria.sort_by! { |c| c.fetch("id") }
      allowed = @criteria.to_h { |c| [c.fetch("id"), c] }
      raise Invalid, "Unknown criterion or fact shape" unless facts.all? { |f| f.is_a?(Hash) && allowed.key?(f["criterion_id"]) && STATES.include?(f["state"]) }
      @facts = facts.group_by { |f| f.fetch("criterion_id") }
    end

    def evaluate
      checks = @criteria.map { |c| c.merge(assess(c)) }
      rubrics = RUBRICS.keys.to_h do |rubric|
        rows = checks.select { |c| c["rubric"] == rubric && c["status"] != "not_applicable" }
        earned = rows.count { |c| c["status"] == "satisfied" }
        [rubric, { "earned" => earned, "possible" => rows.size, "percent" => rows.empty? ? nil : display(Rational(earned, rows.size)) }]
      end
      fractions = rubrics.values.filter_map { |r| Rational(r["earned"], r["possible"]) if r["possible"].positive? }
      fraction = fractions.empty? ? 0.to_r : fractions.sum / fractions.size
      blocked = checks.reject { |c| %w[satisfied not_applicable].include?(c["status"]) }
      critical = blocked.select { |c| c["critical"] || c["status"] == "contradictory" }
      { "version" => VERSION, "source_revision" => @revision, "source_digest" => @digest,
        "rubric_digest" => Digest::SHA256.hexdigest(JSON.generate(@criteria)),
        "quality_percent" => display(fraction), "quality_ratio" => [fraction.numerator, fraction.denominator],
        "rubrics" => rubrics, "checks" => checks, "critical_gaps" => critical.map { |c| c.fetch("id") },
        "data_complete" => !fractions.empty? && blocked.empty?, "critical_ready" => critical.empty? }
    end

    private

    def criterion(rubric, field, entity = nil)
      id = [rubric, *entity, field].join(":")
      { "id" => id, "rubric" => rubric, "field" => field, "critical" => CRITICAL.include?(field),
        "allow_na" => OPTIONAL_APPLICABILITY.include?(field) }
    end

    def assess(check)
      rows = @facts.fetch(check.fetch("id"), []).uniq
      return outcome("missing") if rows.empty?
      # A stale declaration has already lost its source authority. It must
      # neither satisfy a criterion nor conflict with a fresh reviewed fact.
      # Conflicting current declarations remain blocking and order-independent.
      results = rows.map { |row| [row, assess_fact(check, row)] }
      current = results.reject { |_, result| result.fetch("status") == "stale" }
      return outcome("stale") if current.empty?
      return outcome("contradictory") if current.map { |row, _| [row["state"], row["value"], row["reason"]] }.uniq.size > 1
      evaluated = current.map(&:last)
      valid = evaluated.select { |result| %w[satisfied not_applicable].include?(result["status"]) }
      return outcome(valid.first.fetch("status"), valid.flat_map { |result| result.fetch("source_ids") }.uniq.sort, valid.first.fetch("evidence_state")) unless valid.empty?
      evaluated.min_by { |result| result.fetch("status") }
    end

    def assess_fact(check, row)
      state = row.fetch("state")
      return outcome(state) if %w[proposed unknown delegated contradictory stale].include?(state)
      refs = row["source_refs"]
      return outcome("unbound") unless refs.is_a?(Array) && !refs.empty? && refs.all? { |ref| ref.is_a?(Hash) && ref["id"].is_a?(String) && ref["digest"].is_a?(String) && SHA.match?(ref["digest"]) }
      return outcome("stale") unless refs.all? { |ref| @sources[ref["id"]].is_a?(Hash) && @sources[ref["id"]]["digest"] == ref["digest"] && @sources[ref["id"]]["active"] == true }
      private_cases = refs.filter_map { |ref| @sources.fetch(ref.fetch("id"))["private_case_id"] }
      if private_cases.any? && (private_cases.size != 1 || check.fetch("id") != "portfolio:case:#{private_cases.sole}:evidence" ||
          state != "supported" || row["value"] != CaseArtifact::REVIEW_VALUE)
        return outcome("invalid")
      end
      kinds = refs.map { |ref| @sources.fetch(ref.fetch("id"))["kind"] }
      manual = refs.map { |ref| @sources.fetch(ref.fetch("id")) }.select { |source| source.key?("manual_case_id") }
      if manual.any?
        return outcome("invalid") unless manual.one? && kinds.sort == %w[owner_answer owner_review] &&
          CaseDeclaration.matches_fact?(manual.sole, criterion: check.fetch("id"), state: state, value: row["value"], reason: row["reason"])
      end
      return outcome("unconfirmed") unless (kinds & %w[owner_answer owner_review]).any?
      ids = refs.map { |ref| ref.fetch("id") }.uniq.sort
      field = check.fetch("field")
      if state == "not_applicable"
        return outcome("invalid") unless check["allow_na"] && kinds.include?("owner_review") && text?(row["reason"])
        return outcome("not_applicable", ids, state)
      end
      if state == "excluded" || state == "quote_only"
        permitted = state == "quote_only" ? field == "pricing" : DISPOSITIONS.include?(field)
        return outcome("invalid") unless permitted && text?(row["reason"])
        return outcome("invalid") if INVENTORIES.key?(field) && @entity_ids.fetch(INVENTORIES.fetch(field), []).any?
      else
        return outcome("invalid") unless valid_value?(field, row["value"])
        if field == "profession_refs"
          endpoints = row.fetch("value").map { |id| @identities.fetch(["profession", id]) }
          endpoints << @identities.fetch(["skill", check.fetch("id").split(":")[2]])
          return outcome("invalid") unless state == "confirmed"
          bindings = endpoints.map { |entity| entity.slice("id", "kind", "source_refs") }.sort_by { |entity| entity.fetch("id") }
          current = endpoints.all? do |entity|
            bound = entity.fetch("source_refs", [])
            bound.any? && bound.all? { |ref| refs.include?(ref) }
          end
          return outcome("stale") unless current && row["profession_bindings"] == bindings
        end
        return outcome("unsupported") if state == "supported" && !kinds.include?("artifact")
        return outcome("unsupported") if field == "evidence" && state != "supported"
      end
      outcome("satisfied", ids, state)
    end

    def valid_value?(field, value)
      if INVENTORIES.key?(field)
        return value.is_a?(Array) && !value.empty? && value.all? { |v| v.is_a?(String) } && value.uniq == value &&
          value.sort == @entity_ids.fetch(INVENTORIES.fetch(field), [])
      end
      case field
      when "capability_refs", "profession_refs"
        kind = field == "capability_refs" ? "skill" : "profession"
        value.is_a?(Array) && !value.empty? && value.all? { |v| @entity_ids.fetch(kind, []).include?(v) } && value.uniq == value
      when "level" then LEVELS.include?(value)
      when "autonomy" then AUTONOMY.include?(value)
      when "willingness" then WILLINGNESS.include?(value)
      when "pricing"
        value.is_a?(Hash) && value["currency"].is_a?(String) && /\A[A-Z]{3}\z/.match?(value["currency"]) &&
          value["amount_minor"].is_a?(Integer) && value["amount_minor"] >= 0 && %w[hour day project package consultation].include?(value["unit"])
      else
        LIST_FIELDS.include?(field) ? value.is_a?(Array) && !value.empty? && value.all? { |v| text?(v) } && value.uniq == value : text?(value)
      end
    end

    def text?(value)
      value.is_a?(String) && value.valid_encoding? && !value.strip.empty? && !value.match?(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/)
    end

    def outcome(status, ids = [], evidence = nil)
      { "status" => status, "source_ids" => ids, "source_refs" => ids.map { |id| { "id" => id, "digest" => @sources.fetch(id).fetch("digest") } },
        "evidence_state" => evidence }
    end

    def display(fraction)
      return 100.0 if fraction == 1
      [(fraction * 100).round(1).to_f, 99.9].min
    end
  end
end
