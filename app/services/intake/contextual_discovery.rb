require "digest"
require "json"

module Intake
  # V2.4 first bounded, deterministic discovery seam. Not a live AI planner.
  # Only the actual verified recipient may review the exact approved package.
  # Each block gets one stable decision, not an invented business fact.
  class ContextualDiscovery
    VERSION = "context_v1".freeze
    PREFIX = "context_v1_block_".freeze
    MAX_NOTE = 200
    CUSTOM_OPTION = "custom".freeze
    EXCLUSIVE_OPTIONS = %w[unknown delegate custom].freeze
    class Invalid < StandardError; end
    class Stale < Invalid; end

    def initialize(intake:, client:)
      @intake = intake
      @client = client
      raise ActiveRecord::RecordNotFound unless client&.verified_client? && intake&.persisted? && intake.client_user_id == client.id
      @invitation = ClientRequestInvitation.find_by!(
        project_intake_id: intake.id, claimed_by_user_id: client.id, recipient_user_id: client.id,
        workspace_id: intake.workspace_id)
      raise ActiveRecord::RecordNotFound unless @invitation.document_bound?
    end

    def plan
      @client.reload
      @invitation.reload
      approved = @invitation.approved_document_for_claimed_request!(client: @client, intake: @intake)
      row = @invitation.invitation_draft_revision
      row.client_presentation_for(approved)
      questions = row.package.fetch("blocks").map do |block|
        status = block.fetch("status")
        options = case status
        when "known", "proposed" then %w[retain clarify exclude unknown delegate]
        when "unknown" then %w[clarify unknown delegate exclude]
        when "excluded" then %w[retain_exclusion reconsider unknown delegate]
        else raise Invalid, "Unsupported source state"
        end
        source = { "revision_id" => row.id, "block_id" => block.fetch("id"),
                   "section" => block.fetch("section"), "status" => status }
        if (kind = block["decision_kind"])
          source["decision_kind"] = kind
          options = InvitationDraft::DecisionCatalog.options(kind)
          source["depends_on"] = block.fetch("depends_on") if block.key?("depends_on")
        end
        {
          "id" => PREFIX + Digest::SHA256.hexdigest(block.fetch("id"))[0, 32],
          "source" => source,
          "text" => block.fetch("human"),
          "option_ids" => options,
          "mode" => kind ? InvitationDraft::DecisionCatalog.mode(kind) : "single"
        }
      end
      digest = Digest::SHA256.hexdigest(JSON.generate([
        VERSION, @intake.id, @client.id, @invitation.id, @invitation.seed_project_type,
        row.client_digest, questions
      ]))
      { "version" => VERSION, "digest" => digest, "project_type" => @invitation.seed_project_type,
        "questions" => questions }
    end

    # Read the recipient's persisted decisions for this exact approved plan.
    # Explicit unknown/delegated choices count as answered, not resolved facts.
    # Never infer a choice from the source status or an unrelated legacy row.
    def review
      current_plan = plan
      questions = current_plan.fetch("questions")
      answers = @intake.intake_answers.where(question_key: questions.map { |q| q.fetch("id") })
        .includes(:intake_answer_revisions).index_by(&:question_key)
      items = []
      questions.each do |item|
        dependency_digest = nil
        if (parent_id = item.dig("source", "depends_on"))
          parent = items.find { |q| q.dig("source", "block_id") == parent_id }
          next unless parent&.dig("answer", "option_id") == "multiple_seats"
          dependency_digest = Digest::SHA256.hexdigest(JSON.generate([
            current_plan.fetch("digest"), parent.fetch("id"), parent.fetch("answer")
          ]))
          item = item.merge("dependency_digest" => dependency_digest)
        end
        answer = answers[item.fetch("id")]
        unless answer
          items << item.merge("answer" => nil)
          next
        end

        revision = answer.intake_answer_revisions.find { |row| row.revision == answer.revision }
        snapshot = revision&.snapshot
        unless snapshot.is_a?(Hash) && snapshot["context_digest"] == current_plan.fetch("digest") &&
               snapshot["plan_version"] == VERSION && snapshot["source"] == item.fetch("source") &&
               snapshot["author_role"] == "client" && answer.snapshot.all? { |key, value| snapshot[key] == value } &&
               self.class.valid_selection?(item, answer.selected_options) &&
               answer.selected_options == self.class.canonical_selection(item, answer.selected_options) &&
               !answer.unsure? && answer.other_text.blank? && answer.comment.to_s.length <= MAX_NOTE &&
               (!answer.selected_options.include?(CUSTOM_OPTION) || answer.comment.present?)
          raise Stale, "Saved answer does not match current context"
        end

        if dependency_digest && snapshot["dependency_digest"] != dependency_digest
          # Old answer remains in the revision ledger, but must be explicitly
          # reviewed again under the new parent revision. No deletion or write on GET.
          items << item.merge("answer" => nil, "base_revision" => answer.revision)
          next
        end
        choice = item.fetch("mode") == "multiple" ?
          { "option_ids" => answer.selected_options } : { "option_id" => answer.selected_options.first }
        items << item.merge("answer" => choice.merge("note" => answer.comment.to_s, "revision" => answer.revision))
      end
      current_plan.merge("questions" => items,
                         "answered_count" => items.count { |item| item["answer"].present? },
                         "question_count" => items.length)
    end

    # Presentation-only extension; preserve historical plan and receipt digests.
    def self.selectable_options(item)
      item.fetch("option_ids") + [CUSTOM_OPTION]
    end

    def self.valid_selection?(item, values)
      return false unless item && values.is_a?(Array) && values.any? &&
        values.all? { |value| value.is_a?(String) && selectable_options(item).include?(value) } &&
        values.uniq == values
      return values.one? unless item.fetch("mode") == "multiple"

      values.one? || (values & EXCLUSIVE_OPTIONS).empty?
    end

    def self.canonical_selection(item, values)
      selectable_options(item) & values
    end

    def self.receipt_digest(review)
      Digest::SHA256.hexdigest(JSON.generate(review))
    end

    # Only the actual workspace owner can read the submitted recipient decisions.
    def self.submitted_for_owner(intake:, owner:)
      raise ActiveRecord::RecordNotFound unless owner&.role == "owner" &&
        intake.workspace&.owner_user_id == owner.id
      invitation = intake.client_request_invitation
      raise ActiveRecord::RecordNotFound unless invitation&.document_bound? && invitation.submitted_at.present?

      new(intake: intake, client: intake.client_user).review
    end

    def question(id)
      plan.fetch("questions").find { |item| item.fetch("id") == id }
    end

    # One explicit choice; no mutation on GET, no spend, no implicit agreement.
    # The invitation lock serializes decisions with the existing submit action.
    # The intake lock serializes answer revision writes with legacy owner quiz.
    def save!(context_digest:, question_id:, option_id: nil, option_ids: nil, note:, base_revision:, dependency_digest: nil)
      unless context_digest.is_a?(String) && question_id.is_a?(String) &&
             note.is_a?(String) && note.length <= MAX_NOTE &&
             base_revision.is_a?(Integer) && base_revision >= 0
        raise Invalid, "Invalid answer envelope"
      end
      unless (Rails.env.development? || Rails.env.test?) && ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] == "true"
        raise Invalid, "Local pilot unavailable"
      end
      @invitation.with_lock do
        raise Stale, "Request already submitted" if @invitation.submitted_at.present?
        @intake.with_lock do
          current_plan = plan
          raise Stale, "Context has changed" unless current_plan.fetch("digest") == context_digest
          # Active question set is derived from verified persisted parent answers.
          # A stale/hidden child cannot be saved, even with a valid base plan digest.
          item = review.fetch("questions").find { |q| q.fetch("id") == question_id }
          raise Invalid, "Unknown question" unless current_plan.fetch("questions").any? { |q| q.fetch("id") == question_id }
          raise Stale, "Dependency changed" unless item && item["dependency_digest"] == dependency_digest
          values = if item && item.fetch("mode") == "multiple"
            option_ids if option_id.nil?
          elsif option_ids.nil? && option_id.is_a?(String)
            [option_id]
          end
          raise Invalid, "Unknown question or invalid selection" unless self.class.valid_selection?(item, values)
          raise Invalid, "Custom decision requires text" if values.include?(CUSTOM_OPTION) && note.strip.empty?
          answer = @intake.intake_answers.find_or_initialize_by(question_key: question_id)
          attributes = { selected_options: self.class.canonical_selection(item, values), other_text: "", unsure: false, comment: note.strip }
          unchanged = answer.persisted? && answer.selected_options == attributes[:selected_options] &&
            answer.other_text.to_s == "" && !answer.unsure? && answer.comment.to_s == attributes[:comment] &&
            (!dependency_digest || item["answer"].present?)
          # Exact immediate replay is idempotent, not a second revision.
          if unchanged && [answer.revision, answer.revision - 1].include?(base_revision)
            next answer
          end
          raise Stale, "Answer revision has changed" unless answer.revision == base_revision
          answer.assign_attributes(attributes)
          answer.revision += 1
          answer.save!
          snapshot = answer.snapshot.merge("context_digest" => context_digest,
            "plan_version" => VERSION, "source" => item.fetch("source"), "author_role" => "client")
          snapshot["dependency_digest"] = dependency_digest if dependency_digest
          answer.intake_answer_revisions.create!(revision: answer.revision, snapshot: snapshot)
          answer
        end
      end
    end
  end
end
