module Intake
  # Evidence-preserving extraction. It intentionally DOES NOT hallucinate
  # atomic stories or acceptance tests from ambiguous free text.
  # Each filled domain produces one candidate requiring owner decomposition.
  class RequirementCandidates
    MAX_ROWS = 12

    # V2.4 typed candidate projection, not a persisted legacy scope revision.
    # Only submitted, recipient-authored decisions are eligible. Preserve the
    # invitation block IDs and answer revisions instead of flattening to the
    # twelve legacy text sections or inventing acceptance tests.
    def self.from_submitted_context(intake:, owner:)
      review = ContextualDiscovery.submitted_for_owner(intake: intake, owner: owner)
      unless review.fetch("question_count").positive? &&
             review.fetch("answered_count") == review.fetch("question_count")
        raise ContextualDiscovery::Invalid, "Incomplete contextual submission"
      end

      rows = review.fetch("questions").map do |item|
        answer = item.fetch("answer")
        multiple = item.fetch("mode") == "multiple"
        decisions = multiple ? answer.fetch("option_ids") : [answer.fetch("option_id")]
        decision = decisions.first
        kind = item.dig("source", "decision_kind")
        status = if decisions.include?(ContextualDiscovery::CUSTOM_OPTION)
          "unknown" # authored alternative must be interpreted, not silently agreed
        elsif multiple
          (decisions & %w[unknown delegate]).any? ? "unknown" : "suggested"
        elsif kind
          InvitationDraft::DecisionCatalog.candidate_status(decision)
        else
          case decision
          when "retain" then "suggested"
          when "exclude", "retain_exclusion" then "excluded"
          when "unknown", "delegate", "clarify", "reconsider" then "unknown"
          else raise ContextualDiscovery::Invalid, "Unsupported decision"
          end
        end
        row = {
          "id" => item.dig("source", "block_id"),
          "source" => item.fetch("source").merge(
            "type" => "contextual_answer", "question_id" => item.fetch("id"),
            "answer_revision" => answer.fetch("revision"), "author_role" => "client"),
          "statement" => item.fetch("text"),
          "status" => status,
          "client_decision" => decision,
          "client_note" => answer.fetch("note"),
          "acceptance_criteria" => []
        }
        if multiple
          row.delete("client_decision")
          row["client_decisions"] = decisions
        end
        if kind
          row["impact_keys"] = InvitationDraft::DecisionCatalog.impacts(kind)
          row["source"]["dependency_digest"] = item.fetch("dependency_digest") if item.key?("dependency_digest")
          # Item-level digest permits selective invalidation without coupling
          # unrelated requirements to a global receipt digest.
          row["decision_digest"] = Digest::SHA256.hexdigest(JSON.generate(row))
        end
        row
      end
      {
        "version" => "contextual_candidates_v1",
        "receipt_digest" => ContextualDiscovery.receipt_digest(review),
        "project_type" => review.fetch("project_type"),
        "requirements" => rows
      }
    end

    def initialize(scope_revision:, previous_sets: [])
      @scope_revision = scope_revision
      @previous_sets = previous_sets
    end

    def build
      historical = @previous_sets.flat_map(&:requirements)
      prior_ids = historical.to_h { |r| [r.dig("source", "section"), r["id"]] }
      next_id = historical.filter_map { |r| r["id"].split("-").last.to_i }.max.to_i

      IntakeScopeSections::KEYS.each_with_object([]) do |section, output|
        answer = @scope_revision.answers[section]
        next unless answer
        next unless IntakeScopeSections::KEYS.include?(section)
        text = answer.fetch("text", "").to_s.strip
        next if text.empty?

        id = prior_ids.fetch(section) do
          next_id += 1
          format("R-%03d", next_id)
        end
        output << {
          "id" => id,
          "source" => {
            "type" => "intake_scope_revision",
            "revision_id" => @scope_revision.id,
            "section" => section
          },
          "statement" => text,
          # A client marking a section confirmed is not mutual scope approval.
          "status" => answer["status"] == "excluded" ? "excluded" : "suggested",
          "acceptance_criteria" => []
        }
      end.take(MAX_ROWS)
    end
  end
end
