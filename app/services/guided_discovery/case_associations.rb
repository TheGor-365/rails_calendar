module GuidedDiscovery
  # Explicit owner-private associations between already registered identities.
  # They describe the work, not evidence of competence, an offer, or rights.
  # Store only exact identity/source bindings in the immutable discovery draft.
  class CaseAssociations
    class Invalid < StandardError; end
    VERSION = "case_associations_v1".freeze
    KINDS = %w[skill service].freeze
    ID = /\AE-[0-9a-f]{64}\z/

    def self.valid_ids?(ids)
      ids.is_a?(Array) && ids.uniq == ids && ids.all? { |id| id.is_a?(String) && id.valid_encoding? && id.bytesize == 66 && ID.match?(id) }
    end

    def self.read(plan:, sources:, case_id:)
      entity = CaseSourceLink.current_entity!(plan, sources, case_id)
      targets = current_targets(plan, sources)
      entry = plan.fetch("case_associations", {})[case_id]
      entry = reconcile_entry(entry, entity, targets) if entry
      { "state" => entry&.fetch("state") || "missing",
        "selected_ids" => entry&.fetch("targets", [])&.map { |target| target.fetch("id") } || [],
        "options" => KINDS.to_h { |kind| [kind, targets.values.select { |target| target.fetch("kind") == kind }
          .sort_by { |target| [target.fetch("label").downcase, target.fetch("id")] }
          .map { |target| target.slice("id", "label") }] } }
    end

    def self.write(plan:, sources:, case_id:, skill_ids:, service_ids:)
      entity = CaseSourceLink.current_entity!(plan, sources, case_id)
      targets = current_targets(plan, sources)
      selections = { "skill" => skill_ids, "service" => service_ids }
      unless selections.all? { |kind, ids| valid_ids?(ids) &&
          ids.all? { |id| targets[id]&.fetch("kind") == kind } }
        raise Invalid, "Unknown, stale or wrong-kind case association"
      end
      bindings = selections.values.flatten.sort.map { |id| binding(targets.fetch(id)) }
      entries = plan.fetch("case_associations", {}).dup
      if bindings.empty?
        return plan unless entries.key?(case_id)
        entries.delete(case_id)
      else
        entries[case_id] = { "version" => VERSION, "state" => "self_reported",
          "case_source_refs" => entity.fetch("source_refs"), "targets" => bindings }
      end
      entries.empty? ? plan.except("case_associations") : plan.merge("case_associations" => entries)
    end

    # Independently invalidate changed bindings. The prior exact links remain
    # in history, but never silently return on a later source rebind.
    def self.reconcile(plan, sources:)
      return plan unless plan.key?("case_associations")
      targets = current_targets(plan, sources)
      entries = plan.fetch("case_associations").to_h do |id, entry|
        entity = begin
          CaseSourceLink.current_entity!(plan, sources, id)
        rescue CaseSourceLink::UnknownCase
          nil
        end
        [id, reconcile_entry(entry, entity, targets)]
      end
      plan.merge("case_associations" => entries)
    end

    def self.current_targets(plan, sources)
      plan.fetch("entities").filter_map do |entity|
        id = entity.fetch("id")
        next unless KINDS.include?(entity.fetch("kind")) && id.is_a?(String) && ID.match?(id)
        refs = entity.fetch("source_refs")
        next unless refs.any? && refs.all? { |ref|
          source = sources[ref.fetch("id")]
          source && source["active"] == true && source["digest"] == ref.fetch("digest") &&
            !source.key?("private_case_id") && !source.key?("manual_case_id") &&
            !Plan::UNRESOLVED.include?(source["disposition"])
        }
        [id, entity]
      end.to_h
    end
    private_class_method :current_targets

    def self.binding(target)
      target.slice("id", "kind", "source_refs")
    end
    private_class_method :binding

    def self.reconcile_entry(entry, entity, targets)
      unless entity && entry["version"] == VERSION && entry["case_source_refs"] == entity.fetch("source_refs")
        return { "version" => VERSION, "state" => "stale", "targets" => [] }
      end
      previous = entry.fetch("targets")
      current = previous.select { |ref| targets[ref.fetch("id")] && binding(targets.fetch(ref.fetch("id"))) == ref }
      entry.merge("targets" => current,
        "state" => entry.fetch("state") == "stale" || current != previous ? "stale" : "self_reported")
    end
    private_class_method :reconcile_entry
  end
end
