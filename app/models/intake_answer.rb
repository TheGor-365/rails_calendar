class IntakeAnswer < ApplicationRecord
  belongs_to :project_intake
  has_many :intake_answer_revisions, dependent: :restrict_with_exception

  validates :question_key, presence: true, length: { maximum: 64 },
                           uniqueness: { scope: :project_intake_id }
  validates :other_text, length: { maximum: 300 }
  validates :comment, length: { maximum: 500 }
  validates :revision, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :valid_quiz_choice

  def snapshot
    {
      "question_key" => question_key,
      "selected_options" => selected_options,
      "other_text" => other_text.to_s,
      "unsure" => unsure,
      "comment" => comment.to_s
    }
  end

  private

  def valid_quiz_choice
    if question_key.to_s.start_with?(Intake::ContextualDiscovery::PREFIX)
      return validate_contextual_choice
    end

    question = Intake::QuizCatalog.question(project_intake&.project_type, question_key)
    unless question
      errors.add(:question_key, "is not part of this demo questionnaire")
      return
    end

    unless selected_options.is_a?(Array) && selected_options.length <= 10 &&
           selected_options.all? { |v| v.is_a?(String) && question[:options].key?(v) } &&
           selected_options.uniq.length == selected_options.length
      errors.add(:selected_options, "contain invalid or duplicate options")
      return
    end

    if question[:mode] == :single && selected_options.length > 1
      errors.add(:selected_options, "allow only one choice")
    end
    if unsure && (selected_options.any? || other_text.present?)
      errors.add(:unsure, "cannot be combined with other choices")
    elsif !unsure && selected_options.empty? && other_text.blank?
      errors.add(:base, "Choose an option, add your own answer, or select Not sure")
    end
  end

  def validate_contextual_choice
    question = Intake::ContextualDiscovery.new(intake: project_intake, client: project_intake&.client_user).question(question_key)
    valid = Intake::ContextualDiscovery.valid_selection?(question, selected_options) &&
      selected_options == Intake::ContextualDiscovery.canonical_selection(question, selected_options) && !unsure? &&
      other_text.blank? && comment.to_s.length <= Intake::ContextualDiscovery::MAX_NOTE &&
      (!selected_options.include?(Intake::ContextualDiscovery::CUSTOM_OPTION) || comment.present?)
    errors.add(:selected_options, "contain an invalid contextual decision") unless valid
  rescue ActiveRecord::RecordNotFound, InvitationDraftRevision::IntegrityError, Intake::ContextualDiscovery::Invalid
    errors.add(:question_key, "is not part of the approved client context")
  end
end
