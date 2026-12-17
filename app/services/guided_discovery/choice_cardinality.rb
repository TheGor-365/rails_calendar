require "json"
require_relative "quality"

module GuidedDiscovery
  # Policy over trusted, server-selected criterion fields, not provider claims.
  # Keep legacy packets and saved question/answer contracts unchanged.
  class ChoiceCardinality
    class Invalid < StandardError; end
    VERSION = "professional_choice_cardinality_v1".freeze

    def self.for_target(target)
      field = target.fetch("field")
      return "multiple" if Quality::LIST_FIELDS.include?(field)
      return "single" if field == "level"
      "contextual"
    end

    # Resolve only canonical Quality criteria. Historical adaptive cards can
    # retain an obsolete multiple flag; derive the current input policy from
    # their typed criterion without mutating the immutable saved revision.
    def self.field_for_criterion(criterion_id)
      return nil unless criterion_id.is_a?(String)

      parts = criterion_id.split(":", -1)
      case parts.size
      when 2
        rubric, field = parts
        Quality::RUBRICS.fetch(rubric, []).include?(field) ? field : nil
      when 4
        rubric, kind, entity_id, field = parts
        definition = Quality::ENTITY_FIELDS[kind]
        return nil unless definition && definition.fetch(0) == rubric &&
          Quality::ID.match?(entity_id) && definition.fetch(1).include?(field)

        field
      end
    end

    def self.for_card(card)
      field = field_for_criterion(card["criterion_id"])
      field ? for_target("field" => field) : "contextual"
    end

    def self.multiple?(card)
      policy = for_card(card)
      policy == "multiple" || (policy == "contextual" && card.fetch("multiple") == true)
    end

    def self.provider_input(context)
      targets = context.fetch("targets").map do |target|
        target.merge("choice_cardinality" => for_target(target))
      end
      JSON.generate(Plan.canonical(context.merge("choice_policy_version" => VERSION, "targets" => targets)))
    end

    # Run after AdaptiveContext validates the target/source bindings.
    def self.validate!(context, proposal)
      targets = context.fetch("targets").to_h { |target| [target.fetch("attempt_key"), target] }
      proposal.fetch("questions").each do |question|
        target = targets.fetch(question.fetch("attempt_key"))
        policy = for_target(target)
        multiple = question.fetch("multiple")
        unless [true, false].include?(multiple) &&
            (policy == "contextual" || multiple == (policy == "multiple"))
          raise Invalid, "Criterion choice cardinality mismatch"
        end
      end
      true
    end
  end
end
