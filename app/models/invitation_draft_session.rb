# Private owner preparation state, not a client invitation or accepted request.
class InvitationDraftSession < ApplicationRecord
  class Conflict < StandardError; end
  class Invalid < StandardError; end

  belongs_to :workspace
  belongs_to :discovery_entry, class_name: "AiSpendEntry", optional: true
  has_one :selection_checkpoint, class_name: "InvitationSelectionCheckpoint", dependent: :delete
  has_many :invitation_draft_revisions, dependent: :restrict_with_exception
  has_many :ai_spend_entries, dependent: :restrict_with_exception
  STATES = %w[draft generating questions ready failed].freeze

  validates :creation_key, format: { with: /\A[0-9a-f]{32}\z/ }
  validates :title, length: { in: 5..120 }
  validates :goal, length: { in: 10..3000 }
  validates :locale, inclusion: { in: %w[en ru hy es] }
  validates :state, inclusion: { in: STATES }

  MAX_DISCOVERY_ROUNDS = 2

  def begin_discovery!(revision:, followup: false)
    with_lock do
      return false if state == "generating"
      return false unless followup ? (state == "ready" && discovery_round == 1 && questions.any?) : state == "draft"
      check_revision!(revision)
      raise Conflict if ai_operation_pending?
      update!(state: "generating", authorized_at: Time.current,
        pending_request_digest: nil, discovery_round: followup ? 2 : 1)
      true
    end
  end

  # Persist the exact server-calculated request identity before the ledger or network.
  def bind_discovery!(digest)
    with_lock do
      raise Conflict unless state == "generating" && pending_request_digest.nil?
      raise Invalid unless digest.is_a?(String) && digest.match?(/\A[0-9a-f]{64}\z/)
      update!(pending_request_digest: digest)
    end
  end

  # Recovery never reserves money, calls the provider or modifies billing.
  # In-progress/uncertain entries stay blocked; only an exact settled result is reusable.
  def recover_discovery!
    with_lock do
      return unless %w[generating failed].include?(state) && pending_request_digest.present?
      profile = workspace.professional_profile
      entry = profile&.ai_spend_entries&.find_by(
        request_digest: pending_request_digest, operation: InvitationDraft::Discovery::VERSION)
      return unless entry&.status == "settled"
      apply_discovery!(entry)
    end
  end

  def complete_discovery!(entry)
    with_lock do
      # A concurrent recovery may already have applied the same settled result.
      return if discovery_entry_id == entry.id && %w[questions ready].include?(state) && pending_request_digest.nil?
      raise Conflict unless state == "generating"
      apply_discovery!(entry)
    end
  end

  # Only the worker that received a definitive pre-reservation budget denial
  # may restore the discovery state. No ambiguous provider attempt is retried.
  def block_discovery_for_budget!
    with_lock do
      raise Conflict unless state == "generating"
      update!(state: discovery_round == 2 ? "ready" : "draft",
        discovery_round: discovery_round - 1, pending_request_digest: nil)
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

  def ai_operation_pending?
    state == "generating" || composition_request["status"] == "pending" ||
      %w[pending candidate].include?(refinement_request["status"])
  end

  # Only an unstarted structured task can be edited in place. Existing
  # provider attempts, answers and immutable document history are never reset.
  def selection_editable?
    selection_seed["version"] == "selection_v2" &&
      state == "draft" && discovery_round == 0 && authorized_at.nil? &&
      discovery_entry_id.nil? && pending_request_digest.nil? &&
      questions.empty? && answers.empty? &&
      composition_request.empty? && refinement_request.empty? &&
      !ai_spend_entries.exists? && !invitation_draft_revisions.exists?
  end

  # The optional block runs only for a changed canonical selection, while
  # the row lock and transaction are still held. Request authorization stays
  # in the controller; recovery and other model mutations do not emit events.
  def update_selection!(revision:, attributes:, checkpoint_version: nil)
    with_lock(requires_new: true) do
      check_revision!(revision)
      raise Conflict unless selection_editable?
      seed = attributes.fetch(:selection_seed)
      raise Invalid unless seed["version"] == "selection_v2"
      # A changed approved catalog requires a separate explicit reconciliation.
      raise Conflict unless seed["catalog_digest"] == selection_seed["catalog_digest"]
      checkpoint = InvitationSelectionCheckpoint.find_by(invitation_draft_session_id: id)
      raise Conflict unless checkpoint&.version == checkpoint_version
      if checkpoint
        raise Conflict unless checkpoint.base_revision == lock_version &&
          checkpoint.catalog_digest == seed["catalog_digest"]
      end
      # Exact semantic no-op preserves even a historical generated title.
      unless attributes.except(:title).all? { |name, value| public_send(name) == value }
        # Require new consent for any modified source; keep lifetime allocation.
        update!(attributes.merge(ai_authorized_until: nil))
        yield self if block_given?
      end
      # Canonical save and matching checkpoint removal commit together.
      checkpoint&.destroy!
    end
  end

  def display_title
    InvitationDraft::Selection.display_title(selection_seed, locale: locale) || title
  end

  def private_projection
    { id: id, title: title, display_title: display_title,
      goal: goal, locale: locale, state: state,
      selection_editable: selection_editable?, revision: lock_version, questions: questions, answers: answers, selection_seed: selection_seed,
      action_detail_projection: InvitationDraft::Selection.action_detail_projection(selection_seed, locale: locale),
      discovery_round: discovery_round, max_discovery_rounds: MAX_DISCOVERY_ROUNDS,
      composition_status: composition_request["status"], refinement_status: refinement_request["status"],
      ai_budget: InvitationDraft::SessionBudget.summary(self),
      updated_at: updated_at }
  end

  private

  def apply_discovery!(entry)
    unless entry.status == "settled" && entry.operation == InvitationDraft::Discovery::VERSION &&
           pending_request_digest.present? && entry.request_digest == pending_request_digest &&
           entry.professional_profile_id == workspace.professional_profile&.id &&
           entry.result["locale"] == locale
      raise Invalid, "Invalid discovery result"
    end
    cards = InvitationDraft::Protocol.question_cards(
      "questions" => entry.result.fetch("questions").map { |card| card.slice("id", "text", "options", "multiple") }
    )
    if discovery_round == 2
      previous_text = questions.map { |card| card.fetch("text").strip.downcase }
      cards = cards.reject { |card| previous_text.include?(card.fetch("text").strip.downcase) }
        .uniq { |card| card.fetch("text").strip.downcase }
      used_ids = questions.map { |card| card.fetch("id") }
      next_id = 1
      cards = cards.map do |card|
        next_id += 1 while used_ids.include?("Q-#{next_id}")
        id = "Q-#{next_id}"
        used_ids << id
        card.merge("id" => id)
      end
    end
    combined = discovery_round == 2 ? questions + cards : cards
    next_state = combined.all? { |card| answers.key?(card.fetch("id")) } ? "ready" : "questions"
    update!(discovery_entry: entry, pending_request_digest: nil, questions: combined, state: next_state)
  end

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
