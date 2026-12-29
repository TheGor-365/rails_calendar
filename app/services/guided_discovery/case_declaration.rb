module GuidedDiscovery
  # A manual, owner-authored case identity in the existing adaptive registry.
  # Only digests of the declared narrative are kept on the entity; the actual
  # values live in the existing typed reviews. This source cannot attest
  # evidence, rights, a different case, or the completeness of an inventory.
  class CaseDeclaration
    class Invalid < StandardError; end
    VERSION = "owner_case_declaration_v1".freeze
    FIELDS = %w[case_problem contribution case_solution outcome case_methods].freeze
    MAX_LABEL = 180
    MAX_VALUE = 1000
    MAX_METHODS = 12
    # Reject obvious contact, credential and URL patterns. This is a bounded
    # guard, not a PII detector; the owner is explicitly asked for safe summaries.
    SENSITIVE = /(?:https?:\/\/|[\w.+-]+@[\w.-]+\.[a-z]{2,}|-----BEGIN|\b(?:password|secret|api[ _-]?key|bearer|token|credential)\b|\b[\w-]{40,}\b|\d{7,})/i

    def self.normalize(input)
      unless input.is_a?(Hash) && (input.keys - (["label"] + FIELDS)).empty? && input.key?("label") &&
          input.values.all? { |value| value.is_a?(String) && value.valid_encoding? && value.bytesize <= MAX_VALUE * 4 }
        raise Invalid, "Invalid case declaration"
      end
      label = text(input.fetch("label"), MAX_LABEL)
      raise Invalid, "Case title required" if label.empty?
      fields = FIELDS.filter_map do |field|
        raw = input.fetch(field, "")
        if field == "case_methods"
          methods = raw.split(/[;\n]/).map { |item| text(item, MAX_LABEL) }.reject(&:empty?).uniq
          raise Invalid, "Too many case methods" if methods.size > MAX_METHODS
          [field, methods] if methods.any?
        else
          value = text(raw, MAX_VALUE)
          [field, value] if value.present?
        end
      end.to_h
      { "label" => label, "fields" => fields }
    end

    def self.entity(declaration)
      label = declaration.fetch("label")
      id = AdaptivePlan.entity_identity("case", label)
      marker = { "version" => VERSION, "field_digests" => declaration.fetch("fields").transform_values { |value| Plan.digest(value) } }
      row = { "id" => id, "kind" => "case", "label" => label,
        "case_draft_version" => Quality::CASE_DRAFT_VERSION, "owner_case_declaration" => marker }
      source_id, source = source_for(row)
      row.merge("source_refs" => [{ "id" => source_id, "digest" => source.fetch("digest") }])
    end

    def self.sources(plan)
      plan.fetch("entities").filter_map do |entity|
        next unless entity.key?("owner_case_declaration")
        id, source = source_for(entity)
        unless entity.fetch("source_refs") == [{ "id" => id, "digest" => source.fetch("digest") }]
          raise AdaptivePlan::Invalid, "Case declaration source changed"
        end
        [id, source]
      end.to_h
    end

    def self.source_for(entity)
      marker = entity.fetch("owner_case_declaration")
      fields = marker["field_digests"]
      unless entity.fetch("kind") == "case" && entity.fetch("id") == AdaptivePlan.entity_identity("case", entity.fetch("label")) &&
          marker["version"] == VERSION && fields.is_a?(Hash) && (fields.keys - FIELDS).empty? &&
          fields.values.all? { |digest| digest.is_a?(String) && Quality::SHA.match?(digest) }
        raise AdaptivePlan::Invalid, "Invalid case declaration source"
      end
      id = entity.fetch("id")
      source_id = "CD-#{Plan.digest([VERSION, id])}"
      [source_id, { "kind" => "owner_answer", "active" => true,
        "digest" => Plan.digest([VERSION, id, entity.fetch("label"), fields]),
        "manual_case_id" => id, "manual_case_values" => fields }]
    end

    def self.matches_fact?(source, criterion:, state:, value:, reason:)
      id = source["manual_case_id"]
      field = criterion.to_s.split(":").last
      id.is_a?(String) && FIELDS.include?(field) && criterion == "portfolio:case:#{id}:#{field}" &&
        state == "confirmed" && reason.nil? &&
        source.fetch("manual_case_values", {})[field] == Plan.digest(value)
    end

    def self.text(raw, max)
      # Newlines/tabs in an input are ordinary whitespace, not new facts.
      raise Invalid, "Invalid case text" if raw.match?(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/) || raw.match?(SENSITIVE)
      value = raw.strip.gsub(/\s+/, " ")
      raise Invalid, "Case text too long" if value.length > max
      value
    end
    private_class_method :text
  end
end
