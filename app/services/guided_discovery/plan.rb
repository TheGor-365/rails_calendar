require "digest"
require "json"
require_relative "choice_cardinality"
require_relative "choice_assessment"
require_relative "choice_condition"

module GuidedDiscovery
  # Pure, domain-neutral validation and revision transformations. Provider
  # output is a proposal only. No authorization, database or provider side effects.
  class Plan
    class Invalid < StandardError; end
    VERSION = "guided_discovery_v1".freeze
    MAX_BATCH = 6
    MAX_QUESTIONS = 18
    MAX_ID = 100
    MAX_NOTE = 200
    SPECIAL = %w[unknown delegate custom].freeze
    ADAPTIVE_SPECIAL = (SPECIAL + ["discuss"]).freeze
    PENDING_AGREEMENT = %w[discuss conditional].freeze
    UNRESOLVED = (%w[unknown delegate] + PENDING_AGREEMENT).freeze
    LOCALES = %w[en ru hy es].freeze

    def self.digest(value)
      Digest::SHA256.hexdigest(JSON.generate(canonical(value)))
    end

    def self.canonical(value)
      case value
      when Hash then value.keys.sort.to_h { |key| [key, canonical(value.fetch(key))] }
      when Array then value.map { |item| canonical(item) }
      else value
      end
    end

    def self.empty(locale:)
      raise Invalid, "Unsupported locale" unless LOCALES.include?(locale)
      { "version" => VERSION, "locale" => locale, "next_id" => 1,
        "questions" => [], "answers" => {}, "needs_followup" => false }
    end

    # A round can be generated only from saved answers to all current cards.
    # Provider cannot choose persisted IDs, override answers or assert facts.
    # References to prior answers bind the new question to those exact answers.
    def self.append(plan, proposal:, source_ids:)
      require_plan!(plan)
      raise Invalid, "Unanswered questions" unless plan.fetch("questions").all? { |q| plan.fetch("answers").key?(q.fetch("id")) }
      unless proposal.is_a?(Hash) && proposal.keys == ["questions"] &&
          proposal["questions"].is_a?(Array) && proposal["questions"].size.between?(0, MAX_BATCH) &&
          plan.fetch("questions").size + proposal["questions"].size <= MAX_QUESTIONS &&
          plan.fetch("next_id") + proposal["questions"].size - 1 <= MAX_ID
        raise Invalid, "Invalid question round"
      end
      previous = plan.fetch("questions")
      answers = plan.fetch("answers")
      raise Invalid, "Discovery already complete" if plan["generation_complete"] == true
      if proposal.fetch("questions").empty?
        raise Invalid, "Initial discovery cannot be empty" if previous.empty?
        return plan.merge("generation_complete" => true, "needs_followup" => false)
      end
      allowed = source_ids + answers.keys
      used_text = previous.map { |q| q.fetch("text").downcase }
      next_id = plan.fetch("next_id")
      added = proposal.fetch("questions").map do |raw|
        unless raw.is_a?(Hash) && raw.keys.sort == %w[multiple options source_ids text] &&
            text?(raw["text"], 300) && [true, false].include?(raw["multiple"]) &&
            raw["options"].is_a?(Array) && raw["options"].size.between?(2, 5) &&
            raw["options"].all? { |label| text?(label, 180) } &&
            raw["options"].map { |label| label.strip.downcase }.uniq.size == raw["options"].size &&
            raw["source_ids"].is_a?(Array) && raw["source_ids"].size <= 8 &&
            raw["source_ids"].all? { |id| id.is_a?(String) && allowed.include?(id) } &&
            raw["source_ids"].uniq == raw["source_ids"]
          raise Invalid, "Invalid question"
        end
        question = raw.fetch("text").strip
        raise Invalid, "Repeated question" if used_text.include?(question.downcase)
        used_text << question.downcase
        id = "Q-#{next_id}"
        next_id += 1
        refs = raw.fetch("source_ids").sort
        {
          "id" => id, "text" => question, "multiple" => raw.fetch("multiple"),
          "options" => raw.fetch("options").each_with_index.map { |label, index| { "id" => "O-#{index + 1}", "label" => label.strip } },
          "source_ids" => refs,
          "answer_sources" => refs.select { |ref| answers.key?(ref) }.to_h { |ref| [ref, digest(answers.fetch(ref))] }
        }
      end
      plan.merge("questions" => previous + added, "next_id" => next_id, "needs_followup" => false)
    end

    # Only an explicit saved answer counts as progress. A changed source
    # invalidates dependent cards transitively; unrelated answers survive.
    # The caller keeps the old immutable revision, including removed cards.
    def self.special_choices(card, adaptive: false)
      adaptive && card["criterion_id"].is_a?(String) && !card["criterion_id"].empty? ? ADAPTIVE_SPECIAL : SPECIAL
    end

    def self.answer(plan, question_id:, selected:, note:, assessments: nil, conditions: nil, adaptive: false)
      require_plan!(plan)
      card = plan.fetch("questions").find { |q| q.fetch("id") == question_id }
      raise Invalid, "Unknown question" unless card
      special = special_choices(card, adaptive: adaptive)
      allowed = card.fetch("options").map { |o| o.fetch("id") } + special
      multiple = adaptive ? ChoiceCardinality.multiple?(card) : card.fetch("multiple")
      unless selected.is_a?(Array) && selected.any? && selected.all? { |id| id.is_a?(String) && allowed.include?(id) } &&
          selected.uniq == selected && (multiple || selected.one?) &&
          (selected.one? || (selected & special).empty?) &&
          note.is_a?(String) && note.valid_encoding? && note.length <= MAX_NOTE &&
          !note.match?(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/) &&
          (!selected.include?("custom") || !note.strip.empty?)
        raise Invalid, "Invalid answer"
      end
      value = { "selected" => allowed & selected, "note" => note.strip }
      previous_answers = plan.fetch("answers")
      previous = previous_answers[question_id]
      if previous&.key?("assessment")
        ChoiceAssessment.validate_stored!(card: card, selected: previous.fetch("selected"),
          assessment: previous.fetch("assessment"))
      end
      assessment = ChoiceAssessment.build(card: card, selected: value.fetch("selected"), values: assessments,
        previous: previous && previous["assessment"])
      value["assessment"] = assessment if assessment
      if previous&.key?("conditions")
        ChoiceCondition.validate_stored!(card: card, selected: previous.fetch("selected"),
          conditions: previous.fetch("conditions"), adaptive: adaptive)
      end
      conditional = ChoiceCondition.build(card: card, selected: value.fetch("selected"), values: conditions,
        previous: previous && previous["conditions"], adaptive: adaptive)
      value["conditions"] = conditional if conditional
      return plan if previous == value
      answers = previous_answers.merge(question_id => value)
      retained = plan.fetch("questions").select do |q|
        valid = q.fetch("answer_sources").all? { |ref, hash| answers.key?(ref) && digest(answers.fetch(ref)) == hash }
        answers.delete(q.fetch("id")) unless valid
        valid
      end
      plan.merge("questions" => retained, "answers" => answers, "generation_complete" => false,
        "needs_followup" => plan.fetch("needs_followup") || retained.size < plan.fetch("questions").size)
    rescue ChoiceAssessment::Invalid, ChoiceCondition::Invalid => error
      raise Invalid, error.message
    end

    def self.remaining_capacity(plan)
      require_plan!(plan)
      [[MAX_QUESTIONS - plan.fetch("questions").size, MAX_ID - plan.fetch("next_id") + 1].min, 0].max
    end

    def self.progress(plan)
      require_plan!(plan)
      total = plan.fetch("questions").size
      answers = plan.fetch("answers")
      answered = answers.size
      { "answered" => answered, "total" => total, "remaining" => total - answered,
        "unresolved" => answers.count { |_, a| (a.fetch("selected") & SPECIAL).any? },
        "remaining_capacity" => remaining_capacity(plan),
        "capacity_exhausted" => remaining_capacity(plan).zero?,
        "needs_followup" => plan.fetch("needs_followup"),
        "generation_complete" => plan["generation_complete"] == true,
        "reviewable" => total.positive? && answered == total && !plan.fetch("needs_followup"),
        "next_question_id" => plan.fetch("questions").find { |q| !answers.key?(q.fetch("id")) }&.fetch("id") }
    end

    def self.require_plan!(plan)
      unless plan.is_a?(Hash) && plan["version"] == VERSION && LOCALES.include?(plan["locale"]) &&
          plan["questions"].is_a?(Array) && plan["answers"].is_a?(Hash) &&
          [true, false].include?(plan["needs_followup"]) &&
          plan["next_id"].is_a?(Integer) && plan["next_id"].between?(1, MAX_ID + 1)
        raise Invalid, "Unsupported stored plan"
      end
    end
    private_class_method :require_plan!

    def self.text?(value, limit)
      value.is_a?(String) && value.valid_encoding? && !value.strip.empty? &&
        value.length <= limit && !value.match?(/[\u0000-\u001f\u007f]/)
    end
    private_class_method :text?
  end
end
