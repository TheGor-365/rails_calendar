module GuidedDiscovery
  # Conservative, deterministic proposal checks, not a general semantic scorer.
  # Keep this policy version immutable for recovery of settled requests.
  class QuestionProbePolicy
    class Invalid < StandardError; end
    VERSION = "professional_question_probe_v1".freeze
    BINARY = %w[yes no да нет sí si այո ոչ].freeze

    def self.validate!(context:, plan:, proposal:)
      targets = context.fetch("targets").to_h { |target| [target.fetch("attempt_key"), target] }
      prior = plan.fetch("questions").map do |card|
        signature(card.fetch("text"), card.fetch("options").map { |option| option.fetch("label") },
          card.fetch("source_ids"))
      end
      batch = []
      proposal.fetch("questions").each do |question|
        target = targets.fetch(question.fetch("attempt_key"))
        options = question.fetch("options")
        # Shape and cardinality are validated by the existing pipeline.
        next unless question["text"].is_a?(String) && question["text"].valid_encoding? &&
          options.is_a?(Array) && options.all? { |label| label.is_a?(String) && label.valid_encoding? }
        if Quality::INVENTORIES.key?(target.fetch("field")) &&
            options.any? && options.all? { |label| BINARY.include?(normalize(label)) }
          raise Invalid, "Inventory choices contain no concrete entries"
        end
        key = signature(question.fetch("text"), options, question.fetch("source_ids"))
        # Do not equate distinct follow-ups or changed source sets. Only
        # reject the narrow interrogative substitution with identical choices.
        if batch.include?(key) || (target.fetch("action") == "ask" && prior.include?(key))
          raise Invalid, "Equivalent question and choice set"
        end
        batch << key
      end
      true
    end

    def self.signature(text, options, sources)
      stem = normalize(text).sub(/[?？؟]+\z/, "").strip
      stem = stem.sub(/\A(?:which|what) /, "")
      [stem, options.map { |label| normalize(label) }.sort, sources.sort]
    end
    private_class_method :signature

    def self.normalize(text)
      text.unicode_normalize(:nfc).downcase.gsub(/[[:space:]]+/, " ").strip
    end
    private_class_method :normalize
  end
end
