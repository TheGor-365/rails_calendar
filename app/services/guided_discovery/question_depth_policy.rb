module GuidedDiscovery
  # Bounded, deterministic checks for low-information probes. This is a
  # supplement to QuestionProbePolicy v1, not a semantic equivalence scorer.
  # Keep the policy immutable for recovery of previously settled requests.
  class QuestionDepthPolicy
    class Invalid < StandardError; end
    VERSION = "professional_question_depth_v1".freeze
    GENERIC_CHOICES = [
      "yes", "no", "maybe", "not sure", "unknown", "don't know", "do not know",
      "да", "нет", "возможно", "не уверен", "не уверена", "не знаю", "неизвестно",
      "sí", "si", "no", "quizás", "tal vez", "no sé", "no se", "no estoy seguro", "no estoy segura",
      "այո", "ոչ", "գուցե", "չգիտեմ", "վստահ չեմ"
    ].freeze
    INTERROGATIVES = /\A(?:which|what|какие именно|какой|какая|какое|какие|qué|cuál|cuáles|ո՞ր|ի՞նչ|որ|ինչ) /u

    def self.validate!(context:, plan:, proposal:)
      targets = context.fetch("targets").to_h { |target| [target.fetch("attempt_key"), target] }
      previous = plan.fetch("questions").map do |card|
        signature(card.fetch("text"), card.fetch("options").map { |option| option.fetch("label") },
          card.fetch("source_ids"))
      end
      batch = []
      proposal.fetch("questions").each do |question|
        target = targets.fetch(question.fetch("attempt_key"))
        options = question.fetch("options")
        next unless question["text"].is_a?(String) && question["text"].valid_encoding? &&
          options.is_a?(Array) && options.all? { |label| label.is_a?(String) && label.valid_encoding? }

        # Distinguish explicit absences/limits and unresolved dispositions from
        # generic agreement. Clarification/review of a concrete claim has its
        # own purpose and can legitimately require a binary decision.
        field = target.fetch("field")
        skill = target.fetch("criterion_id").start_with?("hard_skills:skill:")
        structured_case = target.fetch("criterion_id").start_with?("portfolio:case:") && Quality::CASE_DRAFT_FIELDS.include?(field)
        if target.fetch("action") == "ask" &&
            (Quality::INVENTORIES.key?(field) || structured_case || (skill && Quality::ENTITY_FIELDS.fetch("skill").last.include?(field))) &&
            options.any? && options.all? { |label| GENERIC_CHOICES.include?(normalize(label).sub(/[.!?？؟…]+\z/u, "").strip) }
          raise Invalid, "Question choices do not distinguish concrete professional information"
        end
        key = signature(question.fetch("text"), options, question.fetch("source_ids"))
        if batch.include?(key) || (target.fetch("action") == "ask" && previous.include?(key))
          raise Invalid, "Equivalent localized question and choice set"
        end
        batch << key
      end
      true
    end

    def self.signature(text, options, sources)
      stem = normalize(text).sub(/\A¿\s*/u, "").sub(/[?？؟]+\z/u, "").strip.sub(INTERROGATIVES, "")
      [stem, options.map { |label| normalize(label) }.sort, sources.sort]
    end
    private_class_method :signature

    def self.normalize(text)
      text.unicode_normalize(:nfc).downcase.gsub(/[[:space:]]+/, " ").strip
    end
    private_class_method :normalize
  end
end
