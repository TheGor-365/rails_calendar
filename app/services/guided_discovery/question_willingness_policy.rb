# frozen_string_literal: true

module GuidedDiscovery
  # Commercial intent is an owner self-report, distinct from ability,
  # autonomy, verified evidence, or any commitment to a client.
  # This version's vocabulary is immutable for paid historical recovery.
  class QuestionWillingnessPolicy
    class Invalid < StandardError; end
    VERSION = "professional_question_willingness_v1"
    MODES = %w[actively_offer consider only_if_simple not_interested].freeze
    LABELS = {
      "en" => ["I actively offer this work", "I would consider an offer for this work",
        "I only take on simple tasks of this kind", "I do not want to offer this work"],
      "ru" => ["Активно предлагаю эту работу", "Готов рассмотреть предложение такой работы",
        "Беру только простые задачи такого типа", "Не хочу предлагать эту работу"],
      "hy" => ["Ակտիվորեն առաջարկում եմ այս աշխատանքը", "Պատրաստ եմ դիտարկել այս աշխատանքի առաջարկը",
        "Ստանձնում եմ միայն այս տեսակի պարզ առաջադրանքներ", "Չեմ ցանկանում առաջարկել այս աշխատանքը"],
      "es" => ["Ofrezco activamente este trabajo", "Consideraría una oferta para este trabajo",
        "Solo acepto tareas sencillas de este tipo", "No quiero ofrecer este trabajo"]
    }.transform_values(&:freeze).freeze

    def self.applies_to?(target)
      target.fetch("field") == "willingness" && target.fetch("action") == "ask" &&
        /\Ahard_skills:skill:[a-zA-Z0-9_-]+:willingness\z/.match?(target.fetch("criterion_id"))
    end
    private_class_method :applies_to?

    def self.applicable?(context)
      context.fetch("targets").any? { |target| applies_to?(target) }
    end

    def self.options(locale)
      MODES.zip(LABELS.fetch(locale)).map { |mode, label| { "mode" => mode, "label" => label } }
    end

    def self.provider_context(context)
      targets = context.fetch("targets").map do |target|
        applies_to?(target) ? target.merge("choice_cardinality" => "single") : target
      end
      context.merge("targets" => targets, "question_willingness_policy_version" => VERSION,
        "willingness_options" => options(context.fetch("locale")))
    end

    def self.validate!(context:, proposal:)
      targets = context.fetch("targets").to_h { |target| [target.fetch("attempt_key"), target] }
      labels = options(context.fetch("locale")).map { |option| option.fetch("label") }
      proposal.fetch("questions").each do |question|
        next unless applies_to?(targets.fetch(question.fetch("attempt_key")))
        unless question["multiple"] == false && question["options"] == labels
          raise Invalid, "Skill willingness choices do not match commercial intent"
        end
      end
      true
    end
  end
end
