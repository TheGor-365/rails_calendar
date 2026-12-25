# frozen_string_literal: true

module GuidedDiscovery
  # A new paid-contract validator for explicit, mutually exclusive delivery
  # conditions. Historical probes and reviewed evidence remain unchanged.
  class QuestionAutonomyPolicy
    class Invalid < StandardError; end
    VERSION = "professional_question_autonomy_v1"
    MODES = %w[independent ai_assisted evaluate_first supervised excluded].freeze
    LABELS = {
      "en" => ["I perform it independently", "I perform it with AI assistance",
        "I need to evaluate the task first", "I perform it under specialist supervision", "I do not perform this work"],
      "ru" => ["Выполняю самостоятельно", "Выполняю с помощью ИИ",
        "Сначала оцениваю задачу", "Выполняю под контролем специалиста", "Не выполняю эту работу"],
      "hy" => ["Կատարում եմ ինքնուրույն", "Կատարում եմ ԱԲ-ի օգնությամբ",
        "Նախ գնահատում եմ առաջադրանքը", "Կատարում եմ մասնագետի վերահսկողությամբ", "Չեմ կատարում այս աշխատանքը"],
      "es" => ["Lo realizo de forma independiente", "Lo realizo con ayuda de IA",
        "Primero necesito evaluar la tarea", "Lo realizo bajo supervisión de un especialista", "No realizo este trabajo"]
    }.transform_values(&:freeze).freeze

    def self.applies_to?(target)
      target.fetch("field") == "autonomy" && target.fetch("action") == "ask" &&
        /\Ahard_skills:skill:[a-zA-Z0-9_-]+:autonomy\z/.match?(target.fetch("criterion_id"))
    end
    private_class_method :applies_to?

    def self.applicable?(context)
      context.fetch("targets").any? { |target| applies_to?(target) }
    end

    def self.options(locale)
      labels = LABELS.fetch(locale)
      MODES.zip(labels).map { |mode, label| { "mode" => mode, "label" => label } }
    end

    # Keep one localized vocabulary in the envelope, not one duplicate per
    # skill. The existing novelty envelope subsequently enforces its budget.
    def self.provider_context(context)
      targets = context.fetch("targets").map do |target|
        applies_to?(target) ? target.merge("choice_cardinality" => "single") : target
      end
      context.merge("targets" => targets, "question_autonomy_policy_version" => VERSION,
        "autonomy_options" => options(context.fetch("locale")))
    end

    # Source/target identity and shape are validated by the adapter first.
    # Exact labels cannot be silently substituted with proficiency, generic
    # assent, invented qualifications or another delivery condition.
    def self.validate!(context:, proposal:)
      targets = context.fetch("targets").to_h { |target| [target.fetch("attempt_key"), target] }
      labels = options(context.fetch("locale")).map { |option| option.fetch("label") }
      proposal.fetch("questions").each do |question|
        next unless applies_to?(targets.fetch(question.fetch("attempt_key")))
        unless question["multiple"] == false && question["options"] == labels
          raise Invalid, "Skill autonomy choices do not match the delivery conditions"
        end
      end
      true
    end
  end
end
