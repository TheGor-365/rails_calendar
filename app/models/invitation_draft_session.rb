# Private owner preparation state, not a client invitation or accepted request.
class InvitationDraftSession < ApplicationRecord
  class Conflict < StandardError; end
  class Invalid < StandardError; end

  belongs_to :workspace
  belongs_to :discovery_entry, class_name: "AiSpendEntry", optional: true
  STATES = %w[draft generating questions ready failed].freeze

  validates :creation_key, format: { with: /\A[0-9a-f]{32}\z/ }
  validates :title, length: { in: 5..120 }
  validates :goal, length: { in: 10..3000 }
  validates :locale, inclusion: { in: %w[en ru hy es] }
  validates :state, inclusion: { in: STATES }

  def begin_discovery!(revision:)
    with_lock do
      return false if state != "draft"
      check_revision!(revision)
      update!(state: "generating", authorized_at: Time.current)
      true
    end
  end

  def complete_discovery!(entry)
    with_lock do
      raise Conflict unless state == "generating"
      unless entry.status == "settled" && entry.operation == InvitationDraft::Discovery::VERSION &&
             entry.professional_profile_id == workspace.professional_profile&.id &&
             entry.result["locale"] == locale
        raise Invalid, "Invalid discovery result"
      end
      cards = InvitationDraft::Protocol.question_cards(
        "questions" => entry.result.fetch("questions").map { |card| card.slice("id", "text", "options", "multiple") }
      )
      update!(discovery_entry: entry, questions: cards, state: cards.empty? ? "ready" : "questions")
    end
  end

  def fail_discovery!
    with_lock { update!(state: "failed") if state == "generating" }
  end

  def save_answer!(question_id:, answer:, revision:)
    with_lock do
      check_revision!(revision)
      raise Conflict unless %w[questions ready].include?(state)
      question = questions.find { |card| card["id"] == question_id }
      raise Invalid, "Unknown question" unless question
      normalized = normalize_answer(question, answer)
      next_answers = answers.merge(question_id => normalized)
      next_state = questions.all? { |card| next_answers.key?(card.fetch("id")) } ? "ready" : "questions"
      update!(answers: next_answers, state: next_state)
    end
  end

  def private_projection
    { id: id, title: title, goal: goal, locale: locale, state: state,
      revision: lock_version, questions: questions, answers: answers,
      updated_at: updated_at }
  end

  private

  def check_revision!(revision)
    raise Conflict unless revision.is_a?(Integer) && revision == lock_version
  end

  def normalize_answer(question, answer)
    raise Invalid, "Invalid answer" unless answer.is_a?(Hash) && answer.keys.sort == %w[custom selected unknown]
    selected, custom, unknown = answer.values_at("selected", "custom", "unknown")
    valid = selected.is_a?(Array) && selected.uniq == selected &&
      selected.all? { |value| question.fetch("options").include?(value) } &&
      (question.fetch("multiple") || selected.size <= 1) &&
      custom.is_a?(String) && custom.length <= 600 && [true, false].include?(unknown)
    raise Invalid, "Invalid answer" unless valid
    custom = custom.strip
    if unknown ? (selected.any? || custom.present?) : (selected.empty? && custom.blank?)
      raise Invalid, "Unknown must be exclusive; provide an answer otherwise"
    end
    { "selected" => selected, "custom" => custom, "unknown" => unknown }
  end
end
