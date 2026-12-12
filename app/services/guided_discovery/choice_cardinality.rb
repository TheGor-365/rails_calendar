require "json"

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
