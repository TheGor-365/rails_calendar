require "json"

module GuidedDiscovery
  # Bounded prior-question context and conservative deterministic duplicate
  # detection. This is not a semantic equivalence or evidence-quality scorer.
  class QuestionNovelty
    class Invalid < StandardError; end
    VERSION = "professional_question_novelty_v1".freeze
    MAX_PRIOR_ROWS = 12
    MAX_PRIOR_BYTES = 3_000

    def self.provider_input(context, plan:, max_bytes:)
      cards = plan.fetch("questions")
      criteria = context.fetch("targets").map { |target| target.fetch("criterion_id") }
      relevant, other = cards.reverse.partition { |card| criteria.include?(card["criterion_id"]) }
      rows = (relevant + other).map { |card| card.slice("id", "criterion_id", "text") }
      selected = []
      envelope = ->(prior) {
        context.merge("question_novelty_version" => VERSION, "prior_questions" => prior,
          "prior_questions_omitted" => rows.size - prior.size)
      }
      rows.each do |row|
        break if selected.size >= MAX_PRIOR_ROWS
        candidate = selected + [row]
        next if JSON.generate(Plan.canonical(candidate)).bytesize > MAX_PRIOR_BYTES
        next if JSON.generate(Plan.canonical(envelope.call(candidate))).bytesize > max_bytes
        selected = candidate
      end
      input = JSON.generate(Plan.canonical(envelope.call(selected)))
      raise Invalid, "Question context exceeds input budget" if input.bytesize > max_bytes
      input
    end

    def self.validate!(plan, proposal)
      seen = plan.fetch("questions").to_h { |card| [question_key(card.fetch("text")), true] }
      proposal.fetch("questions").each do |question|
        text = question["text"]
        options = question["options"]
        # The existing plan validator remains responsible for shape/limits.
        next unless text.is_a?(String) && text.valid_encoding? && options.is_a?(Array) &&
          options.all? { |option| option.is_a?(String) && option.valid_encoding? }
        key = question_key(text)
        if key.empty? || seen.key?(key)
          raise Invalid, "Repeated or empty normalized question"
        end
        seen[key] = true
        labels = options.map { |option| normalize(option) }
        if labels.any?(&:empty?) || labels.uniq.size != labels.size
          raise Invalid, "Repeated or empty normalized choice"
        end
      end
      true
    end

    def self.normalize(text)
      text.unicode_normalize(:nfc).downcase.gsub(/[[:space:]]+/, " ").strip
    end
    private_class_method :normalize

    # Preserve internal punctuation and technical distinctions such as C++
    # and C#. Only terminal interrogative punctuation is interchangeable.
    def self.question_key(text)
      normalize(text).sub(/[?？؟]+\z/, "").strip
    end
    private_class_method :question_key
  end
end
