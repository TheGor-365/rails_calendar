module GuidedDiscovery
  # Per-choice owner-stated conditions remain unresolved, never evidence of agreement.
  class ChoiceCondition
    class Invalid < StandardError; end
    VERSION = "professional_choice_condition_v1".freeze
    PROVENANCE = "owner_self_report".freeze
    MAX_LENGTH = 200

    def self.applicable?(card, adaptive:)
      adaptive && card["criterion_id"].is_a?(String) && !card["criterion_id"].empty?
    end

    def self.build(card:, selected:, values:, previous:, adaptive:)
      return nil if values.nil? && previous.nil?
      unless applicable?(card, adaptive: adaptive) &&
          (values.nil? || (values.is_a?(Hash) && values.keys.all? { |id| id.is_a?(String) }))
        raise Invalid, "Invalid choice conditions"
      end
      concrete = card.fetch("options").map { |option| option.fetch("id") } & selected
      supplied = values || {}
      unless (supplied.keys - concrete).empty? && supplied.values.all? { |value| valid_value?(value) }
        raise Invalid, "Invalid choice conditions"
      end
      prior = previous ? previous.fetch("values") : {}
      normalized = concrete.filter_map do |id|
        value = supplied.fetch(id) { prior[id] }
        [id, value.strip] if value && !value.strip.empty?
      end.to_h
      return nil if normalized.empty?
      { "version" => VERSION, "provenance" => PROVENANCE, "values" => normalized }
    end

    def self.validate_stored!(card:, selected:, conditions:, adaptive:)
      unless conditions.is_a?(Hash) && conditions["values"].is_a?(Hash) &&
          build(card: card, selected: selected, values: conditions.fetch("values"),
            previous: nil, adaptive: adaptive) == conditions
        raise Invalid, "Invalid stored choice conditions"
      end
      true
    end

    def self.project(card:, selected:, conditions:, adaptive:)
      validate_stored!(card: card, selected: selected, conditions: conditions, adaptive: adaptive)
      card.fetch("options").filter_map do |option|
        id = option.fetch("id")
        next unless conditions.fetch("values").key?(id)
        { "option_id" => id, "label" => option.fetch("label"), "state" => "conditional",
          "condition" => conditions.fetch("values").fetch(id), "version" => VERSION, "provenance" => PROVENANCE }
      end
    end

    def self.valid_value?(value)
      value.nil? || (value.is_a?(String) && value.valid_encoding? &&
        value.length <= MAX_LENGTH && !value.match?(/[\u0000-\u001f\u007f]/))
    end
    private_class_method :valid_value?
  end
end
