module GuidedDiscovery
  # Private, deterministic V2 candidate handoff; never creates an offer,
  # grants publication permission or infers a sellable outcome from a skill.
  class Assortment
    VERSION = "professional_assortment_v1".freeze
    POLICY_FIELDS = %w[client_fit:exclusions operations:availability operations:capacity finance:pricing finance:payment consultation:qualification consultation:handoff].freeze

    def self.build(plan:, sources:, source_revision:, source_digest:, revision_digest:)
      raise AdaptivePlan::Invalid, "Invalid assortment binding" unless revision_digest.is_a?(String) && Quality::SHA.match?(revision_digest)
      projection = AdaptivePlan.projection(plan, sources: sources, source_revision: source_revision, source_digest: source_digest)
      new(projection).build(revision_digest)
    end

    def initialize(projection)
      @entities = projection.fetch("entities")
      @sources = projection.fetch("sources")
      @quality = projection.fetch("quality")
      @checks = @quality.fetch("checks").index_by { |check| check.fetch("id") }
      @facts = projection.fetch("facts").group_by { |fact| fact.fetch("criterion_id") }
    end

    def build(revision_digest)
      skills = rows("skill").map { |row| row.merge("mode" => skill_mode(row)) }
      by_id = skills.index_by { |row| row.fetch("id") }
      services = rows("service").map do |row|
        refs = Array(row.dig("facts", "capability_refs", "value"))
        linked = refs.filter_map { |id| by_id[id] }
        modes = linked.map { |skill| skill.fetch("mode") }
        mode = if row.fetch("source_state") != "current" || modes.include?("stale")
          "stale"
        elsif modes.include?("excluded")
          "excluded"
        elsif refs.empty? || linked.size != refs.size || modes.include?("evaluate_first") || row.fetch("gaps").any?
          "evaluate_first"
        elsif modes.include?("conditional")
          "conditional"
        else
          "direct"
        end
        row.merge("mode" => mode, "linked_skill_ids" => linked.map { |skill| skill.fetch("id") },
          "skill_modes" => linked.to_h { |skill| [skill.fetch("id"), skill.fetch("mode")] })
      end
      cases = rows("case").map do |row|
        state = if row.fetch("source_state") != "current"
          "stale"
        elsif row.dig("facts", "sharing_rights", "state") == "excluded"
          "private_only"
        elsif row.dig("facts", "evidence", "state") != "supported"
          "evidence_gap"
        else
          "review_required"
        end
        row.merge("state" => state)
      end
      body = { "version" => VERSION, "source_revision" => @quality.fetch("source_revision"),
        "source_digest" => @quality.fetch("source_digest"), "revision_digest" => revision_digest,
        "visibility" => "private", "state" => "candidate_only", "skills" => skills, "services" => services,
        "cases" => cases, "policy" => POLICY_FIELDS.to_h { |id| [id, field(id)] },
        "faq" => field("consultation:faq"),
        "inventory" => %w[hard_skills:skill_inventory services:service_inventory portfolio:case_inventory].to_h { |id| [id, field(id)] },
        "publication_allowed" => false }
      body.merge("digest" => Plan.digest(body))
    end

    private

    def rows(kind)
      @entities.select { |entity| entity.fetch("kind") == kind }.sort_by { |entity| entity.fetch("id") }.map do |entity|
        rubric, fields = Quality.entity_fields(entity)
        id = entity.fetch("id")
        prefix = "#{rubric}:#{kind}:#{id}:"
        current = entity.fetch("source_refs").any? && entity.fetch("source_refs").all? do |ref|
          source = @sources[ref.fetch("id")]
          source && source["active"] == true && source["digest"] == ref.fetch("digest")
        end
        details = fields.to_h { |name| [name, field(prefix + name)] }
        { "id" => id, "kind" => kind, "label" => current ? entity.fetch("label") : nil,
          "source_state" => current ? "current" : "stale", "source_refs" => entity.fetch("source_refs"),
          "facts" => details, "gaps" => details.filter_map { |name, fact| prefix + name unless %w[satisfied not_applicable].include?(fact.fetch("status")) } }
      end
    end

    def field(id)
      check = @checks.fetch(id)
      result = { "criterion_id" => id, "status" => check.fetch("status") }
      return result unless %w[satisfied not_applicable].include?(check.fetch("status"))
      state = check.fetch("evidence_state")
      fact = @facts.fetch(id, []).find { |row| row.fetch("state") == state }
      return result unless fact
      result.merge(fact.slice("state", "value", "reason"), "source_refs" => check.fetch("source_refs"))
    end

    def skill_mode(row)
      return "stale" if row.fetch("source_state") != "current"
      return "stale" if row.dig("facts", "profession_refs", "status") == "stale"
      level = row.dig("facts", "level", "value")
      autonomy = row.dig("facts", "autonomy", "value")
      willingness = row.dig("facts", "willingness", "value")
      return "excluded" if autonomy == "excluded" || willingness == "not_interested" || row.dig("facts", "willingness", "state") == "excluded"
      return "evaluate_first" if !level || !autonomy || !willingness || autonomy == "evaluate_first" || %w[learning basic].include?(level)
      return "conditional" if autonomy != "independent" || willingness != "actively_offer" ||
        row.fetch("gaps").any? || row.dig("facts", "evidence", "state") != "supported"
      "direct"
    end
  end
end
