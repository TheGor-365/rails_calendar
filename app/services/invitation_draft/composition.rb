require "net/http"
require "json"
require "digest"

module InvitationDraft
  # Initial composition only. Persist the exact request binding before reserving
  # money; never hold a database transaction open during a provider call.
  class Composition
    class Unavailable < StandardError; end
    VERSION = "invitation_compose_v1"
    MAX_OUTPUT_TOKENS = 6000

    def initialize(owner:, draft:)
      @owner = owner
      @draft = draft
    end

    def generate!(revision:, paid_consent:)
      authorize!
      raise Unavailable, "Explicit AI authorization required" unless SessionBudget.authorized?(@draft.reload, paid_consent)
      # Recovery of existing work is free, including when the provider is offline.
      return recover! if @draft.reload.composition_request["status"] == "pending"

      prepared = @draft.with_lock do
        if @draft.composition_request["status"] == "pending"
          nil
        else
          raise InvitationDraftSession::Conflict unless revision.is_a?(Integer) && @draft.lock_version == revision
          raise InvitationDraftSession::Conflict unless @draft.state == "ready" &&
            @draft.questions.all? { |card| @draft.answers.key?(card.fetch("id")) }
          context = current_context
          source = RevisionWriter.source_digest(@draft)
          latest = @draft.invitation_draft_revisions.order(number: :desc).first
          if latest && latest.source_digest == source && latest.context_digest == context.digest
            return latest
          end
          raise InvitationDraftSession::Conflict if %w[pending candidate].include?(@draft.refinement_request["status"])
          raise Unavailable, "AI unavailable" unless OwnerIntelligence::Grok.enabled?
          system = Protocol::SYSTEM + "\n" + Protocol::INSTRUCTIONS.fetch("compose") +
            "\nExplicit unknown answers must remain open for client clarification. Do not present any proposed scope as agreed."
          input = JSON.generate("title" => @draft.title, "goal" => @draft.goal,
            "locale" => @draft.locale, "context" => context.payload,
            "questions_and_answers" => @draft.questions.map { |card| card.merge("answer" => @draft.answers.fetch(card.fetch("id"))) })
          if @draft.selection_seed.present?
            system += "\nThe structured selections are preliminary owner proposals, never confirmed client requirements. Each selection_v2 item binds operations, scopes and situation to its own source; never merge facets across sources or infer agreement. Optional action_details maps selected operation IDs to explicit scope, situation and/or focus proposals. Focus is a selected main work area, not a diagnosis or confirmed requirement. Do not infer facts about unselected areas. Never copy category-wide facets to individual actions or infer allocation from missing details; clarify material gaps, respecting explicit unknowns. Preserve the source and operation association."
            input = JSON.generate(JSON.parse(input).merge("structured_selection" => @draft.selection_seed))
          end
          raise Unavailable, "Input too large" if input.bytesize > 32_000
          model = OwnerIntelligence::Grok::MODEL
          fingerprint = Digest::SHA256.hexdigest(JSON.generate([
            @draft.id, context.profile.id, VERSION, model, system, Protocol::PACKAGE_SCHEMA, input
          ]))
          binding = {
            "status" => "pending", "request_digest" => fingerprint, "source_digest" => source,
            "context_digest" => context.digest, "snapshot_id" => context.snapshot.id,
            "profile_id" => context.profile.id, "bound_revision" => @draft.lock_version + 1,
            "authorized_at" => Time.current.iso8601
          }
          @draft.update!(composition_request: binding)
          { context: context, binding: binding, input: input, system: system, model: model }
        end
      end
      return recover! unless prepared

      binding = prepared.fetch(:binding)
      context = prepared.fetch(:context)
      entry, fresh = SessionBudget.reserve!(draft: @draft, consent: paid_consent, professional_profile: context.profile,
        operation: VERSION, model: prepared.fetch(:model), request_digest: binding.fetch("request_digest")) do
        unless @draft.composition_request == binding && @draft.lock_version == binding["bound_revision"]
          raise AiSpendLedger::Unavailable, "Composition no longer current"
        end
      end
      return recover! unless fresh

      unless IntakeAiQuota.reserve_call!
        AiSpendLedger.cancelled!(entry: entry)
        raise Unavailable, "Daily request limit exceeded"
      end
      endpoint = OwnerIntelligence::Grok::ENDPOINT
      req = Net::HTTP::Post.new(endpoint.request_uri)
      req["Authorization"] = "Bearer #{ENV.fetch('XAI_API_KEY')}"
      req["Content-Type"] = "application/json"
      req.body = JSON.generate(model: prepared.fetch(:model), store: false, tools: [],
        max_output_tokens: MAX_OUTPUT_TOKENS,
        input: [{ role: "system", content: prepared.fetch(:system) }, { role: "user", content: prepared.fetch(:input) }],
        text: { format: { type: "json_schema", name: VERSION, schema: Protocol::PACKAGE_SCHEMA, strict: true } })
      response = Net::HTTP.start(endpoint.host, endpoint.port, use_ssl: true,
        open_timeout: 8, read_timeout: 60) { |http| http.request(req) }
      raise Unavailable, "Provider error" unless response.code == "200"
      raw = JSON.parse(response.body)
      raise Unavailable, "Incomplete provider response" unless raw["status"] == "completed"
      message = raw.fetch("output").find { |part| part["type"] == "message" }
      result = JSON.parse(message.fetch("content").find { |part| part["type"] == "output_text" }.fetch("text"))
      package = Protocol::Package.new(Protocol.normalize_provider_package(result), allowed_evidence_ids: context.evidence_ids)
      AiSpendLedger.settle!(entry: entry, response: raw, result: {
        "draft_id" => @draft.id, "source_digest" => binding.fetch("source_digest"),
        "context_digest" => binding.fetch("context_digest"), "snapshot_id" => binding.fetch("snapshot_id"),
        "locale" => @draft.locale, "package" => package.payload, "package_digest" => package.digest
      })
      recover!
    rescue AiSpendLedger::LimitReached => error
      @draft.with_lock do
        if binding && @draft.composition_request == binding
          @draft.update!(composition_request: binding.merge("status" => "budget_blocked"))
        end
      end
      Rails.logger.warn("Invitation AI budget blocked: #{error.class}")
      raise Unavailable, "Invitation AI budget exhausted"
    rescue Context::Unavailable, AiSpendLedger::ReplayBlocked,
           AiSpendLedger::Unavailable, Net::HTTPError, Timeout::Error, IOError,
           SystemCallError, OpenSSL::SSL::SSLError, SocketError, JSON::ParserError,
           KeyError, NoMethodError, TypeError, ArgumentError, Unavailable => error
      AiSpendLedger.uncertain!(entry: entry) if entry&.persisted? && entry.status == "reserved"
      Rails.logger.warn("Invitation composition unavailable: #{error.class}")
      raise Unavailable, "Invitation composition unavailable"
    end

    # Explicit local recovery. Never reserve, retry, or call Grok here.
    def recover!
      authorize!
      stale = false
      row = @draft.with_lock do
        binding = @draft.composition_request
        if binding["status"] == "applied"
          @draft.invitation_draft_revisions.order(number: :desc).first
        elsif binding["status"] == "pending"
          entry = AiSpendEntry.find_by(professional_profile_id: binding.fetch("profile_id"),
            request_digest: binding.fetch("request_digest"), operation: VERSION, status: "settled")
          next nil unless entry
          result = entry.result
          unless result["draft_id"] == @draft.id && result["source_digest"] == binding["source_digest"] &&
                 result["context_digest"] == binding["context_digest"] && result["snapshot_id"] == binding["snapshot_id"] &&
                 result["locale"] == @draft.locale
            raise InvitationDraftSession::Invalid, "Invalid composition result"
          end
          context = begin
            current_context
          rescue Context::Unavailable
            nil
          end
          if @draft.state != "ready" || @draft.lock_version != binding["bound_revision"] ||
             RevisionWriter.source_digest(@draft) != binding["source_digest"] ||
             !context || context.digest != binding["context_digest"] ||
             context.snapshot.id != binding["snapshot_id"] || context.profile.id != binding["profile_id"]
            @draft.update!(composition_request: binding.merge("status" => "stale"))
            stale = true
            next nil
          end
          package = Protocol::Package.new(result.fetch("package"), allowed_evidence_ids: context.evidence_ids)
          raise InvitationDraftSession::Invalid, "Invalid composition digest" unless package.digest == result["package_digest"]
          saved = RevisionWriter.persist!(draft: @draft, revision: @draft.lock_version,
            context: context, payload: package.payload)
          @draft.update!(composition_request: binding.merge("status" => "applied", "number" => saved.number))
          saved
        end
      end
      raise InvitationDraftSession::Conflict if stale
      row
    end

    private

    def authorize!
      unless (Rails.env.development? || Rails.env.test?) && @owner&.role == "owner" &&
             @draft&.persisted? && @draft.workspace.owner_user_id == @owner.id
        raise Unavailable, "Owner local pilot required"
      end
    end

    def current_context
      Selection.verify_current!(owner: @owner, draft: @draft)
      Context.new(owner: @owner, workspace: @draft.workspace.reload, allow_private_classifications: true)
    end
  end
end
