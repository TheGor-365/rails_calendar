require_relative "choice_cardinality"

module GuidedDiscovery
  # Server-owned, versioned assessment policy. Owner self-report is neither
  # verified competence nor evidence nor a confirmed quality score.
  class ChoiceAssessment
    class Invalid < StandardError; end
    VERSION = "professional_choice_assessment_v1".freeze
    CONFIDENCE_VERSION = "professional_choice_assessment_v2".freeze
    PROVENANCE = "owner_self_report".freeze
    SCALES = {
      "proficiency" => %w[learning basic independent advanced specialist].freeze,
      "applicability" => %w[low medium high].freeze,
      "confidence" => %w[uncertain somewhat_confident confident].freeze
    }.freeze

    def self.dimension(card)
      return nil unless ChoiceCardinality.multiple?(card)
      criterion = card["criterion_id"]
      # Occupational identity is a self-description, not a measure of ability.
      # Do not grade unrelated scalar, commercial or unclassified decisions.
      return "confidence" if %w[identity:professions identity:specializations].include?(criterion)
      return "proficiency" if %w[hard_skills:skill_inventory methods:tools].include?(criterion)
      return "applicability" if %w[identity:activities services:outcomes services:service_inventory].include?(criterion) ||
        ChoiceCardinality.field_for_criterion(criterion) == "capability_refs" ||
        (criterion.is_a?(String) && /\Ahard_skills:skill:[a-zA-Z0-9_-]+:methods\z/.match?(criterion))
      nil
    end

    # Omitted payload preserves retained levels. Explicit null clears a
    # level; newly selected choices are unset. Historical answers remain intact.
    def self.build(card:, selected:, values:, previous:)
      unless values.nil? || (values.is_a?(Hash) && values.keys.all? { |id| id.is_a?(String) })
        raise Invalid, "Invalid choice assessment"
      end
      return nil if values.nil? && previous.nil?
      previous_values = previous ? previous.fetch("values") : {}
      concrete = card.fetch("options").map { |option| option.fetch("id") } & selected
      kind = dimension(card)
      if kind.nil? || concrete.empty?
        raise Invalid, "Assessment not applicable" if values && !values.empty?
        return nil
      end
      supplied = values || {}
      unless (supplied.keys - concrete).empty? && supplied.values.all? { |value| value.nil? || SCALES.fetch(kind).include?(value) }
        raise Invalid, "Invalid choice assessment"
      end
      normalized = concrete.to_h { |id| [id, supplied.fetch(id) { previous_values[id] }] }
      version = kind == "confidence" ? CONFIDENCE_VERSION : VERSION
      { "version" => version, "dimension" => kind, "provenance" => PROVENANCE, "values" => normalized }
    end

    def self.validate_stored!(card:, selected:, assessment:)
      unless assessment.is_a?(Hash) && assessment["values"].is_a?(Hash) &&
          build(card: card, selected: selected, values: assessment.fetch("values"), previous: nil) == assessment
        raise Invalid, "Invalid stored choice assessment"
      end
      true
    end

    def self.project(card:, selected:, assessment:)
      validate_stored!(card: card, selected: selected, assessment: assessment)
      card.fetch("options").filter_map do |option|
        id = option.fetch("id")
        next unless assessment.fetch("values").key?(id)
        { "option_id" => id, "label" => option.fetch("label"), "version" => assessment.fetch("version"),
          "dimension" => assessment.fetch("dimension"), "value" => assessment.fetch("values").fetch(id),
          "provenance" => PROVENANCE }
      end
    end
  end
end
