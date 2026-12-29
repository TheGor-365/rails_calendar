require "json"

module GuidedDiscovery
  # Owner-private portfolio and FAQ proposal protocol. The proposal chooses
  # existing case identities and current typed facts; it cannot supply facts,
  # evidence, sharing rights, prices, or publication authority.
  class PortfolioFaqContext
    class Invalid < StandardError; end
    VERSION = "professional_portfolio_faq_v1".freeze
    MAX_SELECTION = 6
    MAX_FAQ = 12
    MAX_REFS = 8
    MAX_BYTES = 24_000
    FAQ_FIELDS = %w[outcome scope exclusions prerequisites inputs deliverables acceptance pricing].freeze
    POLICY_IDS = Assortment::POLICY_FIELDS
    DRAFT_NARRATIVE_FIELDS = %w[case_problem contribution case_solution outcome case_methods].freeze
    DRAFT_EVIDENCE_FIELDS = %w[evidence sharing_rights].freeze

    # The candidate already retains the exact typed facts, including their
    # provenance. The structured draft is a read-only layout of those facts,
    # not a duplicate fact store or model-authored factual text.
    def self.structured_case?(row)
      (Quality::CASE_DRAFT_FIELDS - row.fetch("facts").keys).empty?
    end

    def self.case_draft_sections(row)
      raise Invalid, "Structured case not prepared" unless structured_case?(row)
      facts = row.fetch("facts")
      { "narrative" => DRAFT_NARRATIVE_FIELDS.map { |field| facts.fetch(field) },
        "evidence" => DRAFT_EVIDENCE_FIELDS.map { |field| facts.fetch(field) } }
    end

    # One current private evidence task per case/source binding. It is a
    # projection of the canonical criterion and existing artifact state, not
    # a separate task store or an authorization/approval. Missing production
    # storage, a stale case, resolved facts and non-actionable review states
    # must not produce an upload task.
    def self.actionable_case_evidence_criterion(row)
      return unless row.fetch("source_state") == "current"
      criterion = "portfolio:case:#{row.fetch("id")}:evidence"
      evidence = row.fetch("facts").fetch("evidence")
      return unless evidence.fetch("criterion_id") == criterion &&
        %w[missing unsupported stale].include?(evidence.fetch("status"))

      criterion
    end

    def self.case_evidence_task(row, artifact)
      return unless artifact
      criterion = actionable_case_evidence_criterion(row)
      return unless criterion

      action = case artifact.fetch("state")
      when "missing" then "upload"
      when "stale", "unavailable" then "replace"
      when "attached"
        if artifact["review_state"] == "unreviewed"
          artifact["review_recorded"] ? "replace" : "review"
        end
      end
      return unless action

      # Stable through upload/review/revocation of the same case binding;
      # a changed entity source gets a new task. Scope is the authorized
      # owner view; this is not an action token or a provider input.
      { "id" => "EG-#{Plan.digest(["case_evidence_task_v1", criterion, row.fetch("source_refs")])}",
        "criterion_id" => criterion, "action" => action,
        "anchor" => action == "review" ? "adaptive-case-artifact-review" : "adaptive-case-artifact-form" }
    end

    def self.build(plan:, sources:, source_revision:, source_digest:, revision_digest:, case_ids:, service_ids:, policy_ids:)
      unless source_revision.is_a?(Integer) && source_revision.positive? &&
          ids?(case_ids, MAX_SELECTION) && ids?(service_ids, MAX_SELECTION) &&
          ids?(policy_ids, POLICY_IDS.size) && (policy_ids - POLICY_IDS).empty? &&
          (case_ids.any? || service_ids.any? || policy_ids.any?)
        raise Invalid, "Invalid portfolio or FAQ scope"
      end
      assortment = Assortment.build(plan: plan, sources: sources, source_revision: source_revision,
        source_digest: source_digest, revision_digest: revision_digest)
      cases = select_rows(assortment.fetch("cases"), case_ids)
      services = select_rows(assortment.fetch("services"), service_ids)
      raise Invalid, "Excluded or stale service" if services.any? { |row| %w[excluded stale].include?(row.fetch("mode")) }
      policy = assortment.fetch("policy").slice(*policy_ids.sort)
      body = { "version" => VERSION, "locale" => plan.fetch("locale"),
        "source_revision" => source_revision, "source_digest" => source_digest,
        "revision_digest" => revision_digest, "assortment_digest" => assortment.fetch("digest"),
        "case_ids" => case_ids.sort, "service_ids" => service_ids.sort, "policy_ids" => policy_ids.sort,
        "cases" => cases, "services" => services.map { |row| row.merge("facts" => row.fetch("facts").slice(*FAQ_FIELDS)) },
        "policy" => policy, "existing_faq" => assortment.fetch("faq"),
        "visibility" => "private", "publication_allowed" => false }
      raise Invalid, "Portfolio or FAQ context exceeds budget" if JSON.generate(body).bytesize > MAX_BYTES
      body.merge("digest" => Plan.digest(body))
    rescue AdaptivePlan::Invalid, Quality::Invalid, AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    # A question is untrusted proposed wording. Its answer remains exact
    # canonical typed facts, never generated prose or an inferred commitment.
    # A case can only be selected by existing ID; incomplete cases stay gaps.
    def self.preview(expected_digest:, proposal:, **basis)
      packet = build(**basis)
      unless expected_digest == packet.fetch("digest") && proposal.is_a?(Hash) &&
          proposal.keys.all? { |key| key.is_a?(String) } && proposal.keys.sort == %w[case_ids faq] &&
          ids?(proposal["case_ids"], MAX_SELECTION) &&
          (proposal["case_ids"] - packet.fetch("case_ids")).empty? &&
          proposal["faq"].is_a?(Array) && proposal["faq"].size <= MAX_FAQ
        raise Invalid, "Invalid portfolio or FAQ proposal"
      end
      cases = packet.fetch("cases").select { |row| proposal.fetch("case_ids").include?(row.fetch("id")) }.map do |row|
        row.merge("id" => "PF-#{Plan.digest([VERSION, row.fetch("id")])}",
          "case_id" => row.fetch("id"), "state" => case_state(row), "visibility" => "private",
          "publication_allowed" => false)
      end
      services = packet.fetch("services").index_by { |row| row.fetch("id") }
      seen = []
      faq = proposal.fetch("faq").map do |raw|
        unless raw.is_a?(Hash) && raw.keys.all? { |key| key.is_a?(String) } &&
            raw.keys.sort == %w[criterion_ids question service_id] &&
            text?(raw["question"], 300) && ids?(raw["criterion_ids"], MAX_REFS) && raw["criterion_ids"].any? &&
            (raw["service_id"].nil? || services.key?(raw["service_id"]))
          raise Invalid, "Invalid FAQ hypothesis"
        end
        service = services[raw.fetch("service_id")]
        fields = service ? service.fetch("facts").values : packet.fetch("policy").values
        allowed = fields.select { |fact| fact.fetch("status") == "satisfied" &&
          %w[confirmed supported excluded quote_only].include?(fact["state"]) }.index_by { |fact| fact.fetch("criterion_id") }
        unless (raw.fetch("criterion_ids") - allowed.keys).empty?
          raise Invalid, "FAQ answer requires current reviewed facts in the selected scope"
        end
        question = raw.fetch("question").strip.gsub(/\s+/, " ")
        identity = [raw.fetch("service_id"), question.downcase]
        raise Invalid, "Duplicate FAQ question" if seen.include?(identity)
        seen << identity
        facts = raw.fetch("criterion_ids").sort.map { |id| allowed.fetch(id) }
        { "id" => "FAQ-#{Plan.digest([VERSION, identity])}", "question" => question,
          "service_id" => raw.fetch("service_id"), "service_mode" => service&.fetch("mode"),
          "answer_facts" => facts, "source_refs" => facts.flat_map { |fact| fact.fetch("source_refs") }.uniq.sort_by { |ref| ref.fetch("id") },
          "state" => "review_required", "visibility" => "private", "publication_allowed" => false }
      end
      raise Invalid, "Portfolio or FAQ proposal exceeds budget" if JSON.generate(proposal).bytesize > MAX_BYTES
      result = { "version" => VERSION, "packet_digest" => expected_digest,
        "source_revision" => packet.fetch("source_revision"), "revision_digest" => packet.fetch("revision_digest"),
        "cases" => cases.sort_by { |row| row.fetch("id") }, "faq" => faq.sort_by { |row| row.fetch("id") },
        "existing_faq" => packet.fetch("existing_faq"), "visibility" => "private",
        "publication_allowed" => false, "state" => cases.empty? && faq.empty? ? "no_change" : "review_required" }
      raise Invalid, "Portfolio or FAQ preview exceeds budget" if JSON.generate(result).bytesize > MAX_BYTES
      result.merge("digest" => Plan.digest(result))
    rescue JSON::GeneratorError, KeyError, TypeError, ArgumentError => error
      raise Invalid, error.message
    end

    # Reuse the exact preview classification in the free owner-only case view.
    # This does not change packet/preview fingerprints, authority or selection.
    def self.case_state(row)
      facts = row.fetch("facts")
      if row.fetch("state") == "private_only"
        "private_only"
      elsif facts.dig("evidence", "state") != "supported"
        "evidence_gap"
      elsif facts.dig("sharing_rights", "state") != "confirmed" && facts.dig("sharing_rights", "state") != "supported"
        "rights_review_required"
      elsif row.fetch("gaps").any?
        "incomplete"
      else
        "review_required"
      end
    end

    def self.select_rows(rows, selected)
      by_id = rows.index_by { |row| row.fetch("id") }
      selected.sort.map do |id|
        row = by_id[id]
        raise Invalid, "Unknown or stale portfolio or service identity" unless row && row.fetch("source_state") == "current"
        row
      end
    end
    private_class_method :select_rows

    def self.ids?(values, max)
      values.is_a?(Array) && values.size <= max && values.uniq == values &&
        values.all? { |id| text?(id, 200) }
    end
    private_class_method :ids?

    def self.text?(value, max)
      value.is_a?(String) && value.valid_encoding? && !value.strip.empty? && value.length <= max &&
        !value.match?(/[\u0000-\u001f\u007f]/)
    end
    private_class_method :text?
  end
end
