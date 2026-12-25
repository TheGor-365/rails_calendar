require "set"
require "json"

module GuidedDiscovery
  # Server-only, pure planning over the same authorized typed evidence used
  # by Quality. Neither provider output nor a browser chooses gaps or grants
  # completion. Attempt keys are context-bound, not a total interview limit.
  class GapPlanner
    class Invalid < StandardError; end
    VERSION = "professional_gap_planner_v1".freeze
    MAX_BATCH = 6
    INVENTORY = Quality::INVENTORIES.invert.freeze
    RESOLVE = %w[contradictory stale unbound invalid].freeze
    REVIEW = %w[proposed unconfirmed].freeze
    # Product-level ordering policy, not a fixed profession questionnaire.
    FOUNDATION = %w[identity:professions hard_skills:skill_inventory portfolio:case_inventory services:service_inventory].freeze

    def self.plan(entities:, facts:, sources:, source_revision:, source_digest:, attempted_keys: [], batch_size: MAX_BATCH)
      unless batch_size.is_a?(Integer) && batch_size.between?(1, MAX_BATCH) &&
          attempted_keys.is_a?(Array) && attempted_keys.all? { |key| key.is_a?(String) && Quality::SHA.match?(key) }
        raise Invalid, "Invalid planning policy"
      end
      quality = Quality.evaluate(entities: entities, facts: facts, sources: sources,
        source_revision: source_revision, source_digest: source_digest)
      checks = quality.fetch("checks").to_h { |check| [check.fetch("id"), check] }
      rows = facts.group_by { |fact| fact.fetch("criterion_id") }
      entity_ids = entities.group_by { |entity| entity.fetch("kind") }.transform_values do |group|
        group.map { |entity| entity.fetch("id") }.uniq.sort
      end
      attempts = attempted_keys.to_set
      gaps = checks.values.reject { |check| resolved?(check) }
      blocked = []
      eligible = gaps.filter_map do |check|
        id = check.fetch("id")
        dependencies = prerequisites(check)
        pending = dependencies.reject { |dependency| resolved?(checks.fetch(dependency)) }
        if pending.any?
          blocked << { "criterion_id" => id, "reason" => "prerequisites", "pending_ids" => pending }
          next
        end
        action = action_for(check.fetch("status"))
        key = attempt_key(check, action, dependencies, checks, rows, sources, entity_ids)
        if attempts.include?(key)
          blocked << { "criterion_id" => id, "reason" => "no_new_information", "pending_ids" => [] }
          next
        end
        { "criterion_id" => id, "rubric" => check.fetch("rubric"), "field" => check.fetch("field"),
          "status" => check.fetch("status"), "critical" => check.fetch("critical"),
          "action" => action, "dependency_ids" => dependencies, "attempt_key" => key }
      end
      targets = eligible.sort_by { |target| priority(target) }.first(batch_size)
      state = if quality.fetch("data_complete")
        "review_required"
      elsif targets.empty?
        "paused_no_progress"
      else
        "next_action"
      end
      { "version" => VERSION, "state" => state, "quality" => quality, "targets" => targets,
        "blocked" => blocked.sort_by { |row| row.fetch("criterion_id") },
        "remaining_gaps" => gaps.size, "eligible_count" => eligible.size }
    end

    def self.resolved?(check)
      %w[satisfied not_applicable].include?(check.fetch("status"))
    end
    private_class_method :resolved?

    def self.prerequisites(check)
      parts = check.fetch("id").split(":")
      dependencies = []
      if parts.size == 4
        kind = parts[1]
        inventory = INVENTORY.fetch(kind)
        rubric = Quality::ENTITY_FIELDS.fetch(kind).first
        dependencies << "#{rubric}:#{inventory}"
      end
      if check.fetch("field") == "capability_refs"
        dependencies << "hard_skills:skill_inventory"
      elsif check.fetch("field") == "profession_refs"
        dependencies << "identity:professions"
      end
      dependencies.uniq.sort
    end
    private_class_method :prerequisites

    def self.action_for(status)
      return "resolve_conflict" if RESOLVE.include?(status)
      return "review_candidate" if REVIEW.include?(status)
      return "request_evidence" if status == "unsupported"
      return "clarify" if %w[unknown delegated].include?(status)
      "ask"
    end
    private_class_method :action_for

    def self.priority(target)
      action = target.fetch("action")
      id = target.fetch("criterion_id")
      [
        target.fetch("status") == "contradictory" ? 0 : 1,
        target.fetch("critical") ? 0 : 1,
        FOUNDATION.index(id) || FOUNDATION.length,
        %w[resolve_conflict review_candidate request_evidence clarify ask].index(action),
        id
      ]
    end
    private_class_method :priority

    def self.attempt_key(check, action, dependencies, checks, rows, sources, entity_ids)
      # Unrelated edits/revisions do not re-enable an identical failed probe.
      # Include relevant typed values and the actual referenced source state,
      # not entire private source payloads or a global revision counter.
      relevant = ([check.fetch("id")] + dependencies).map do |id|
        facts = rows.fetch(id, []).map do |row|
          refs = row["source_refs"]
          refs = refs.map { |ref| Plan.canonical(ref) }.uniq.sort_by { |ref| JSON.generate(ref) } if refs.is_a?(Array)
          row.slice("criterion_id", "state", "value", "reason", "profession_bindings").merge("source_refs" => refs)
        end
        facts = facts.map { |fact| Plan.canonical(fact) }.uniq.sort_by { |fact| JSON.generate(fact) }
        ids = facts.flat_map do |fact|
          refs = fact["source_refs"]
          refs.is_a?(Array) ? refs.filter_map { |ref| ref["id"] if ref.is_a?(Hash) && ref["id"].is_a?(String) } : []
        end.uniq.sort
        source_state = ids.to_h do |source_id|
          source = sources[source_id]
          [source_id, source.is_a?(Hash) ? source.slice("digest", "active", "kind") : nil]
        end
        field = checks.fetch(id).fetch("field")
        kind = Quality::INVENTORIES[field]
        [checks.fetch(id), facts, source_state, kind ? entity_ids.fetch(kind, []) : nil]
      end
      Plan.digest([VERSION, Quality::VERSION, action, relevant])
    end
    private_class_method :attempt_key
  end
end
