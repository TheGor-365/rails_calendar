require "net/http"
require "json"
require "digest"

module InvitationDraft
  # One bounded discovery call. No automatic retries, sending, or persistence
  # outside the existing spend ledger. Controller/session integration follows.
  class Discovery
    class Unavailable < StandardError; end
    class BudgetBlocked < Unavailable; end
    VERSION = "invitation_discover_v1"
    MAX_OUTPUT_TOKENS = 1800

    def initialize(owner:, workspace:)
      @owner = owner
      @workspace = workspace
    end

    def generate!(title:, goal:, locale:, paid_consent:, history: [], answered_questions: [], before_reserve: nil, draft: nil)
      raise Unavailable, "Explicit AI authorization required" unless SessionBudget.authorized?(draft, paid_consent)
      raise Unavailable, "Local pilot only" unless Rails.env.development? || Rails.env.test?
      raise Unavailable, "AI unavailable" unless OwnerIntelligence::Grok.enabled?
      unless Protocol.text?(title, 120) && title.strip.length >= 5 &&
             Protocol.text?(goal, 3000) && goal.strip.length >= 10 &&
             Protocol::LABELS.key?(locale.to_s)
        raise Unavailable, "Invalid task or language"
      end
      Selection.verify_current!(owner: @owner, draft: draft) if draft
      context = Context.new(owner: @owner, workspace: @workspace,
        allow_private_classifications: true, history: history)
      system = Protocol::SYSTEM + "\n" + Protocol::INSTRUCTIONS.fetch("discover")
      input = JSON.generate("title" => title.strip, "goal" => goal.strip,
        "question_language" => locale.to_s, "context" => context.payload)
      if draft&.selection_seed.present?
        system += "\nStructured owner selections are proposed inputs, not client agreement. Each selection_v2 item binds operations, scopes and situation to its own source; never merge facets across sources or infer agreement. Do not ask again for known selected facets; clarify unknowns only when material. Optional action_details maps selected operation IDs to explicit scope, situation and/or focus proposals. Focus is a selected main work area, not a diagnosis or confirmed requirement. Do not infer facts about unselected areas. Never copy category-wide facets to individual actions or infer allocation from missing details; clarify material gaps, respecting explicit unknowns. Preserve the source and operation association."
        input = JSON.generate(JSON.parse(input).merge("structured_selection" => draft.selection_seed))
      end
      raise Unavailable, "Invalid previous answers" unless answered_questions.is_a?(Array) && answered_questions.size <= 6
      if answered_questions.any?
        system += "\nAsk only NEW essential questions. Explicit unknown answers are deferred to the client; do not ask the owner the same question again."
        input = JSON.generate(JSON.parse(input).merge("previous_questions_and_answers" => answered_questions))
      end
      raise Unavailable, "Input too large" if input.bytesize > 24_000
      model = OwnerIntelligence::Grok::MODEL
      identity = [context.profile.id, VERSION, model, system, Protocol::QUESTION_SCHEMA, input]
      identity << draft.id if draft
      fingerprint = Digest::SHA256.hexdigest(JSON.generate(identity))
      before_reserve&.call(fingerprint)
      attributes = { professional_profile: context.profile, operation: VERSION, model: model, request_digest: fingerprint }
      entry, fresh = if draft
        SessionBudget.reserve!(draft: draft, consent: paid_consent, **attributes) do
          unless draft.state == "generating" && draft.pending_request_digest == fingerprint
            raise AiSpendLedger::Unavailable, "Discovery no longer current"
          end
        end
      else
        AiSpendLedger.reserve!(**attributes)
      end
      return entry.reload unless fresh

      unless IntakeAiQuota.reserve_call!
        AiSpendLedger.cancelled!(entry: entry)
        raise Unavailable, "Daily request limit exceeded"
      end
      endpoint = OwnerIntelligence::Grok::ENDPOINT
      req = Net::HTTP::Post.new(endpoint.request_uri)
      req["Authorization"] = "Bearer #{ENV.fetch('XAI_API_KEY')}"
      req["Content-Type"] = "application/json"
      req.body = JSON.generate(model: model, store: false, tools: [],
        max_output_tokens: MAX_OUTPUT_TOKENS,
        input: [{ role: "system", content: system }, { role: "user", content: input }],
        text: { format: { type: "json_schema", name: VERSION,
                          schema: Protocol::QUESTION_SCHEMA, strict: true } })
      response = Net::HTTP.start(endpoint.host, endpoint.port, use_ssl: true,
        open_timeout: 8, read_timeout: 45) { |http| http.request(req) }
      raise Unavailable, "Provider error" unless response.code == "200"
      raw = JSON.parse(response.body)
      raise Unavailable, "Incomplete provider response" unless raw["status"] == "completed"
      message = raw.fetch("output").find { |part| part["type"] == "message" }
      result = JSON.parse(message.fetch("content").find { |part| part["type"] == "output_text" }.fetch("text"))
      raise Unavailable, "Invalid question envelope" unless result.is_a?(Hash) && result.keys == ["questions"]
      cards = Protocol.question_cards(result)
      AiSpendLedger.settle!(entry: entry, response: raw, result: {
        "questions" => cards, "purpose" => "discover", "profile_version" => context.snapshot.version,
        "context_digest" => context.digest, "locale" => locale.to_s
      })
      entry.reload
    rescue AiSpendLedger::LimitReached
      raise BudgetBlocked, "Invitation AI budget exhausted"
    rescue Context::Unavailable, AiSpendLedger::ReplayBlocked,
           AiSpendLedger::Unavailable, Net::HTTPError, Timeout::Error, IOError,
           SystemCallError, OpenSSL::SSL::SSLError, SocketError, JSON::ParserError,
           KeyError, NoMethodError, TypeError, ArgumentError, Unavailable => error
      AiSpendLedger.uncertain!(entry: entry) if entry&.persisted? && entry.status == "reserved"
      Rails.logger.warn("Invitation discovery unavailable: #{error.class}")
      raise Unavailable, "Invitation discovery unavailable"
    end
  end
end
