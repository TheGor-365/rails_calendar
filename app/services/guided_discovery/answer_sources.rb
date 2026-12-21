require "digest"
require "json"
require_relative "plan"

module GuidedDiscovery
  # Read-only projection of saved legacy answers. These are discovery context,
  # NOT typed confirmed facts or independently verified evidence. The caller
  # must supply an authorized, current, integrity-checked revision.
  class AnswerSources
    class Invalid < StandardError; end
    VERSION = "discovery_answer_sources_v1".freeze
    SPECIAL = %w[unknown delegate custom].freeze
    SHA = /\A[0-9a-f]{64}\z/

    def self.build(plan:, source_digest:, adaptive: false)
      raise Invalid, "Invalid source binding" unless source_digest.is_a?(String) && SHA.match?(source_digest)
      return [] if plan.nil?
      unless plan.is_a?(Hash) && plan["version"] == "guided_discovery_v1" &&
          plan["questions"].is_a?(Array) && plan["answers"].is_a?(Hash)
        raise Invalid, "Unsupported answer projection"
      end
      cards = plan.fetch("questions")
      answers = plan.fetch("answers")
      unless cards.all? { |card| card.is_a?(Hash) && card["id"].is_a?(String) }
        raise Invalid, "Invalid question identity"
      end
      ids = cards.map { |card| card.fetch("id") }
      raise Invalid, "Invalid answer identity" unless ids.uniq == ids && (answers.keys - ids).empty?
      cards.filter_map do |card|
        id = card.fetch("id")
        next unless answers.key?(id)
        answer = answers.fetch(id)
        unless answer.is_a?(Hash) && answer["selected"].is_a?(Array) && answer["note"].is_a?(String) &&
            card["text"].is_a?(String) && card["options"].is_a?(Array) && card["answer_sources"].is_a?(Hash) &&
            card["options"].all? { |option| option.is_a?(Hash) && option["id"].is_a?(String) && option["label"].is_a?(String) }
          raise Invalid, "Invalid saved answer"
        end
        special_choices = Plan.special_choices(card, adaptive: adaptive)
        option_ids = card.fetch("options").map { |option| option.fetch("id") }
        raise Invalid, "Duplicate option identity" unless option_ids.uniq == option_ids && (option_ids & Plan::ADAPTIVE_SPECIAL).empty?
        labels = card.fetch("options").to_h { |option| [option.fetch("id"), option.fetch("label")] }
        selected = answer.fetch("selected")
        multiple = adaptive ? ChoiceCardinality.multiple?(card) : card["multiple"] == true
        unless selected.any? && selected.uniq == selected && (selected - (option_ids + special_choices)).empty? &&
            (selected.one? || (selected & special_choices).empty?) && (multiple || selected.one?) &&
            (!selected.include?("custom") || !answer.fetch("note").strip.empty?)
          raise Invalid, "Invalid saved selection"
        end
        unless card.fetch("answer_sources").all? { |ref, digest| answers.key?(ref) && digest == digest_for(answers.fetch(ref)) }
          raise Invalid, "Stale answer dependency"
        end
        special = (selected & special_choices).first
        row = { "id" => id, "kind" => "legacy_owner_answer", "active" => true,
          "digest" => digest_for([VERSION, source_digest, card, answer]),
          "question" => card.fetch("text"), "selected_labels" => selected.filter_map { |key| labels[key] },
          "disposition" => special || "selected", "note" => answer.fetch("note"),
          "dependencies" => card.fetch("answer_sources").keys.sort,
          "status" => (special == "discuss" ? "client_discussion_pending" : "self_report_pending_typed_review") }
        if answer.key?("assessment")
          row["choice_assessments"] = ChoiceAssessment.project(card: card, selected: selected,
            assessment: answer.fetch("assessment"))
        end
        if answer.key?("conditions")
          row["choice_conditions"] = ChoiceCondition.project(card: card, selected: selected,
            conditions: answer.fetch("conditions"), adaptive: adaptive)
          row["disposition"] = "conditional"
          row["status"] = "choice_condition_pending"
        end
        row
      end
    rescue ChoiceAssessment::Invalid, ChoiceCondition::Invalid => error
      raise Invalid, error.message
    end

    def self.digest_for(value)
      Digest::SHA256.hexdigest(JSON.generate(canonical(value)))
    end
    private_class_method :digest_for

    def self.canonical(value)
      case value
      when Hash then value.keys.sort.to_h { |key| [key, canonical(value.fetch(key))] }
      when Array then value.map { |item| canonical(item) }
      else value
      end
    end
    private_class_method :canonical
  end
end
