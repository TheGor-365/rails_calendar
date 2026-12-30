module OwnerIntelligence
  # J1b private persistence seam. Server-side callers only; no HTTP endpoint,
  # provider invocation, approval, publishing or charge in this slice.
  class ProfessionalDiscovery
    class Conflict < StandardError; end
    class Invalid < StandardError; end
    VERSION = "professional_discovery_v1".freeze

    def initialize(owner:, profile:)
      @owner = owner
      @profile = profile
      authorize!
    end

    def read
      scoped do |context, row|
        { "revision" => row&.version || 0, "source_digest" => context.fetch("digest"),
          "sources" => context.fetch("sources"),
          "state" => row.nil? ? "empty" : (row.source_digest == context.fetch("digest") ? "draft" : "stale"),
          "plan" => row&.payload,
          "progress" => row && (adaptive?(row) ? GuidedDiscovery::AdaptivePlan.progress(row.payload) : GuidedDiscovery::Plan.progress(row.payload)) }
      end
    end

    # Internal read-only bridge for the next version of discovery. Legacy
    # answers are context candidates, never automatically typed facts.
    def evidence_context!(source_digest:, base_revision:)
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        {
          "source_revision" => row&.version || 0,
          "source_digest" => context.fetch("digest"),
          "revision_digest" => row&.digest,
          "answer_sources" => adaptive?(row) ? GuidedDiscovery::AdaptivePlan.legacy_sources(row.payload, source_digest: context.fetch("digest")).values :
            GuidedDiscovery::AnswerSources.build(plan: row&.payload, source_digest: context.fetch("digest"))
        }
      end
    rescue GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    # Internal read-only typed review preview. Resolve sources under the
    # existing owner/profile lock; caller cannot supply their own source map.
    # Do not persist in v1 or invalidate an existing paid recovery binding.
    def preview_evidence!(source_digest:, base_revision:, candidates:)
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        draft, sources = typed_evidence_draft(context, row, candidates)
        { "draft" => draft, "projection" => GuidedDiscovery::EvidenceReview.preview(draft: draft, sources: sources) }
      end
    rescue GuidedDiscovery::EvidenceReview::Invalid, GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    # A future owner command must verify the actual review gesture. This
    # method recomputes the exact draft and returns a preview of the decision;
    # no profile approval, provider call, revision write or publication.
    def review_evidence!(source_digest:, base_revision:, candidates:, expected_digest:, decisions:, confirmation:)
      raise Invalid, "Explicit evidence review required" unless confirmation == true
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        draft, sources = typed_evidence_draft(context, row, candidates)
        GuidedDiscovery::EvidenceReview.review(draft: draft, sources: sources,
          expected_digest: expected_digest, actor_id: @owner.id, decisions: decisions)
      end
    rescue GuidedDiscovery::EvidenceReview::Invalid, GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    # Internal transition only: do not expose this command until V2 UI and
    # provider integration are ready. The old exact recovery fingerprint
    # remains unchanged; resolve the current V1 charge before transitioning.
    def start_adaptive!(source_digest:, base_revision:, locale:, confirmation:)
      raise Invalid, "Explicit transition required" unless confirmation == true
      scoped do |context, row|
        check_source!(context, row, source_digest)
        command = GuidedDiscovery::Plan.digest(["start_adaptive", source_digest, base_revision, locale])
        next row if adaptive_replay?(row, base_revision, command)
        check_current!(context, row, source_digest, base_revision)
        raise Invalid, "Adaptive draft already started" if adaptive?(row)
        locales = row ? [row.payload.fetch("locale")] : GuidedDiscovery::Plan::LOCALES
        generation = DiscoveryGeneration.new(owner: @owner, profile: @profile)
        if locales.any? { |lang| generation.transition_blocked?(source_digest: source_digest, base_revision: base_revision, locale: lang) }
          raise Conflict, "Resolve existing discovery attempt before transition"
        end
        plan = GuidedDiscovery::AdaptivePlan.start(legacy: row&.payload, locale: locale)
        persist!(row, context, plan.merge("last_adaptive_command" => command,
          "source_manifest" => context.fetch("sources").map { |source| source.except("facts") }))
      end
    rescue GuidedDiscovery::AdaptivePlan::Invalid => error
      raise Invalid, error.message
    end

    def adaptive_context!(source_digest:, base_revision:)
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        require_adaptive!(row)
        sources = adaptive_sources(context, row)
        { "source_digest" => source_digest, "base_revision" => base_revision, "revision_digest" => row.digest,
          "plan" => row.payload,
          "projection" => GuidedDiscovery::AdaptivePlan.projection(row.payload, sources: sources,
            source_revision: row.version, source_digest: source_digest) }
      end
    rescue GuidedDiscovery::AdaptivePlan::Invalid, GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    # Exact current owner-only assortment projection; no writes or spend.
    def adaptive_assortment!(source_digest:, base_revision:)
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        require_adaptive!(row)
        GuidedDiscovery::Assortment.build(plan: row.payload, sources: adaptive_sources(context, row),
          source_revision: row.version, source_digest: source_digest, revision_digest: row.digest)
      end
    rescue GuidedDiscovery::AdaptivePlan::Invalid, GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    # A read-only index of current case identities for the private library.
    # Case identity sources cannot include evidence artifacts, so no storage
    # bytes, evidence verification, private URLs or narrative enter this read.
    def current_case_library_records
      scoped do |context, row|
        next [] unless adaptive?(row) && row.author_id == @owner.id && row.source_digest == context.fetch("digest")

        sources = adaptive_identity_sources(context, row.payload)
        GuidedDiscovery::CaseSourceLink.current_case_summaries(plan: row.payload, sources: sources).map do |item|
          item.merge("revision_id" => row.id, "revision" => row.version, "revision_at" => row.created_at)
        end
      end
    rescue GuidedDiscovery::AdaptivePlan::Invalid, GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    # Current owner-only task links for the requested canonical quality page.
    # Resolve one source snapshot under the existing lock; no raw file metadata,
    # excerpts, task storage, provider selection or new authorization is exposed.
    def adaptive_case_evidence_tasks!(source_digest:, base_revision:, criterion_ids:)
      require_case_artifact_pilot!
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        require_adaptive!(row)
        sources = adaptive_sources(context, row)
        assortment = GuidedDiscovery::Assortment.build(plan: row.payload, sources: sources,
          source_revision: row.version, source_digest: source_digest, revision_digest: row.digest)
        assortment.fetch("cases").filter_map do |item|
          criterion = GuidedDiscovery::PortfolioFaqContext.actionable_case_evidence_criterion(item)
          next unless criterion && criterion_ids.include?(criterion)
          artifact = GuidedDiscovery::CaseArtifact.read(plan: row.payload, sources: sources,
            profile: @profile, case_id: item.fetch("id"))
          task = GuidedDiscovery::PortfolioFaqContext.case_evidence_task(item, artifact)
          [criterion, task.merge("case_id" => item.fetch("id"))] if task
        end.to_h
      end
    rescue GuidedDiscovery::AdaptivePlan::Invalid, GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    # An explicit private source reference is not an artifact source and is
    # never fed into the existing provider packets or quality score.
    def adaptive_case_source_link!(source_digest:, base_revision:, case_id:)
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        require_adaptive!(row)
        GuidedDiscovery::CaseSourceLink.read(plan: row.payload, sources: adaptive_sources(context, row), case_id: case_id)
      end
    rescue GuidedDiscovery::CaseSourceLink::UnknownCase
      raise ActiveRecord::RecordNotFound
    end

    # Private identity links are explicit assertions, not an inference of skill,
    # proof of completed service, sharing rights, or provider context.
    def adaptive_case_associations!(source_digest:, base_revision:, case_id:)
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        require_adaptive!(row)
        GuidedDiscovery::CaseAssociations.read(plan: row.payload,
          sources: adaptive_identity_sources(context, row.payload), case_id: case_id)
      end
    rescue GuidedDiscovery::CaseSourceLink::UnknownCase
      raise ActiveRecord::RecordNotFound
    end

    def save_adaptive_case_associations!(source_digest:, base_revision:, case_id:, skill_ids:, service_ids:, confirmation:)
      unless confirmation == true && skill_ids.is_a?(Array) && service_ids.is_a?(Array) &&
          GuidedDiscovery::CaseAssociations.valid_ids?(skill_ids) && GuidedDiscovery::CaseAssociations.valid_ids?(service_ids)
        raise Invalid, "Explicit valid case association selection required"
      end
      adaptive_change!(source_digest, base_revision, "case_associations", [case_id, skill_ids.sort, service_ids.sort]) do |row, sources|
        candidate = GuidedDiscovery::CaseAssociations.write(plan: row.payload, sources: sources,
          case_id: case_id, skill_ids: skill_ids, service_ids: service_ids)
        if candidate != row.payload && AdaptiveDiscoveryGeneration.new(owner: @owner, profile: @profile)
            .revision_change_blocked?(source_digest: source_digest, base_revision: base_revision, locale: row.payload.fetch("locale"))
          raise Conflict, "Resolve previous discovery request first"
        end
        candidate
      end
    rescue GuidedDiscovery::CaseSourceLink::UnknownCase
      raise ActiveRecord::RecordNotFound
    rescue GuidedDiscovery::CaseAssociations::Invalid => error
      raise Invalid, error.message
    end

    # The optional manual case form appends the actual owner declaration,
    # not a synthetic interview answer. It uses the same lock, revision,
    # event/outbox and paid-request guard as the existing case commands.
    def declare_adaptive_case!(source_digest:, base_revision:, input:, confirmation:)
      raise Invalid, "Explicit case declaration required" unless confirmation == true
      declaration = GuidedDiscovery::CaseDeclaration.normalize(input)
      adaptive_change!(source_digest, base_revision, "declare_case", declaration) do |row, sources|
        candidate = GuidedDiscovery::AdaptivePlan.declare_case(row.payload, declaration: declaration, sources: sources,
          source_revision: row.version, source_digest: source_digest, revision_digest: row.digest, actor_id: @owner.id)
        if candidate != row.payload && AdaptiveDiscoveryGeneration.new(owner: @owner, profile: @profile)
            .revision_change_blocked?(source_digest: source_digest, base_revision: base_revision, locale: row.payload.fetch("locale"))
          raise Conflict, "Resolve previous discovery request first"
        end
        candidate
      end
      GuidedDiscovery::CaseDeclaration.entity(declaration).fetch("id")
    rescue GuidedDiscovery::CaseDeclaration::Invalid => error
      raise Invalid, error.message
    end

    # Explicit expansion of the existing private, current case only.
    # No AI request, evidence attestation or commercial approval is implied.
    def prepare_adaptive_case_draft!(source_digest:, base_revision:, case_id:, confirmation:)
      raise Invalid, "Explicit case draft preparation required" unless confirmation == true &&
        case_id.is_a?(String) && case_id.match?(/\AE-[0-9a-f]{64}\z/)
      adaptive_change!(source_digest, base_revision, "prepare_case_draft", [case_id]) do |row, sources|
        candidate = GuidedDiscovery::AdaptivePlan.prepare_case_draft(row.payload, sources: sources, case_id: case_id)
        if candidate != row.payload && AdaptiveDiscoveryGeneration.new(owner: @owner, profile: @profile)
            .revision_change_blocked?(source_digest: source_digest, base_revision: base_revision, locale: row.payload.fetch("locale"))
          raise Conflict, "Resolve previous discovery request first"
        end
        candidate
      end
    rescue GuidedDiscovery::CaseSourceLink::UnknownCase
      raise ActiveRecord::RecordNotFound
    end

    def save_adaptive_case_source_link!(source_digest:, base_revision:, case_id:, url:, confirmation:)
      raise Invalid, "Explicit save required" unless confirmation == true
      raise Invalid, "Invalid private source link" unless url.is_a?(String) && url.valid_encoding? &&
        url.bytesize <= GuidedDiscovery::CaseSourceLink::MAX_BYTES &&
        case_id.is_a?(String) && case_id.match?(/\AE-[0-9a-f]{64}\z/)
      adaptive_change!(source_digest, base_revision, "case_source_link", [case_id, url]) do |row, sources|
        candidate = GuidedDiscovery::CaseSourceLink.write(plan: row.payload, sources: sources, case_id: case_id, url: url)
        if candidate != row.payload && AdaptiveDiscoveryGeneration.new(owner: @owner, profile: @profile)
            .revision_change_blocked?(source_digest: source_digest, base_revision: base_revision, locale: row.payload.fetch("locale"))
          raise Conflict, "Resolve previous discovery request first"
        end
        candidate
      end
    rescue GuidedDiscovery::CaseSourceLink::UnknownCase
      raise ActiveRecord::RecordNotFound
    rescue GuidedDiscovery::CaseSourceLink::Invalid => error
      raise Invalid, error.message
    end

    # Owner-private storage pilot. The attachment is never inserted into
    # adaptive_sources; upload is not evidence review or AI access consent.
    def adaptive_case_artifact!(source_digest:, base_revision:, case_id:)
      require_case_artifact_pilot!
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        require_adaptive!(row)
        GuidedDiscovery::CaseArtifact.read(plan: row.payload, sources: adaptive_sources(context, row),
          profile: @profile, case_id: case_id)
      end
    rescue GuidedDiscovery::CaseSourceLink::UnknownCase
      raise ActiveRecord::RecordNotFound
    end

    def save_adaptive_case_artifact!(source_digest:, base_revision:, case_id:, upload:, remove:, permission:, confirmation:)
      require_case_artifact_pilot!
      authorize!
      unless confirmation == true && [true, false].include?(remove) &&
          case_id.is_a?(String) && case_id.match?(/\AE-[0-9a-f]{64}\z/) &&
          ((remove && upload.nil?) || (!remove && permission == true))
        raise Invalid, "Explicit private file permission required"
      end
      prepared = GuidedDiscovery::CaseArtifact.prepare(upload) unless remove
      identity = prepared&.slice(:filename, :type, :digest)&.stringify_keys
      adaptive_change!(source_digest, base_revision, "case_artifact", [case_id, remove, identity]) do |row, sources|
        GuidedDiscovery::CaseArtifact.write(plan: row.payload, sources: sources, profile: @profile,
            case_id: case_id, prepared: prepared) do
          if AdaptiveDiscoveryGeneration.new(owner: @owner, profile: @profile)
              .revision_change_blocked?(source_digest: source_digest, base_revision: base_revision, locale: row.payload.fetch("locale"))
            raise Conflict, "Resolve previous discovery request first"
          end
        end
      end
    rescue GuidedDiscovery::CaseSourceLink::UnknownCase
      raise ActiveRecord::RecordNotFound
    rescue GuidedDiscovery::CaseArtifact::Invalid, ActiveStorage::IntegrityError, ActiveStorage::FileNotFoundError => error
      raise Invalid, "Invalid or unavailable private case file"
    end

    def review_adaptive_case_artifact!(source_digest:, base_revision:, case_id:, attachment_id:, revoke:, confirmation:)
      require_case_artifact_pilot!
      authorize!
      unless confirmation == true && [true, false].include?(revoke) &&
          case_id.is_a?(String) && case_id.match?(/\AE-[0-9a-f]{64}\z/) && attachment_id.is_a?(Integer) && attachment_id.positive?
        raise Invalid, "Explicit exact file evidence review required"
      end
      adaptive_change!(source_digest, base_revision, "case_artifact_review", [case_id, attachment_id, revoke]) do |row, sources|
        GuidedDiscovery::CaseArtifact.review(plan: row.payload, sources: sources, profile: @profile,
          case_id: case_id, attachment_id: attachment_id, revoke: revoke, actor_id: @owner.id,
          source_revision: row.version, source_digest: source_digest, revision_digest: row.digest) do
          if AdaptiveDiscoveryGeneration.new(owner: @owner, profile: @profile)
              .revision_change_blocked?(source_digest: source_digest, base_revision: base_revision, locale: row.payload.fetch("locale"))
            raise Conflict, "Resolve previous discovery request first"
          end
        end
      end
    rescue GuidedDiscovery::CaseSourceLink::UnknownCase
      raise ActiveRecord::RecordNotFound
    end

    def save_adaptive_case_ai_grant!(source_digest:, base_revision:, case_id:, attachment_id:, excerpt:, revoke:, confirmation:)
      require_case_artifact_pilot!
      authorize!
      unless confirmation == true && [true, false].include?(revoke) &&
          case_id.is_a?(String) && case_id.match?(/\AE-[0-9a-f]{64}\z/) &&
          attachment_id.is_a?(Integer) && attachment_id.positive? &&
          (revoke ? excerpt.nil? : excerpt.is_a?(String) && excerpt.bytesize <= GuidedDiscovery::CaseArtifact::MAX_EXCERPT_BYTES)
        raise Invalid, "Explicit bounded case excerpt permission required"
      end
      identity = excerpt && Digest::SHA256.hexdigest(excerpt)
      adaptive_change!(source_digest, base_revision, "case_artifact_ai_grant", [case_id, attachment_id, identity, revoke]) do |row, sources|
        GuidedDiscovery::CaseArtifact.save_ai_grant(plan: row.payload, sources: sources, profile: @profile,
          case_id: case_id, attachment_id: attachment_id, excerpt: excerpt, revoke: revoke, revision: row.version) do
          if AdaptiveDiscoveryGeneration.new(owner: @owner, profile: @profile)
              .revision_change_blocked?(source_digest: source_digest, base_revision: base_revision, locale: row.payload.fetch("locale"))
            raise Conflict, "Resolve previous discovery request first"
          end
        end
      end
    rescue GuidedDiscovery::CaseSourceLink::UnknownCase
      raise ActiveRecord::RecordNotFound
    rescue GuidedDiscovery::CaseArtifact::Invalid
      raise Invalid, "Invalid or unavailable private case excerpt"
    end

    def adaptive_case_artifact_download!(case_id:, attachment_id:)
      require_case_artifact_pilot!
      scoped do |context, row|
        raise ActiveRecord::RecordNotFound unless row && row.source_digest == context.fetch("digest") && adaptive?(row)
        GuidedDiscovery::CaseArtifact.download(plan: row.payload, sources: adaptive_sources(context, row),
          profile: @profile, case_id: case_id, attachment_id: attachment_id)
      end
    rescue GuidedDiscovery::CaseSourceLink::UnknownCase, Conflict
      raise ActiveRecord::RecordNotFound
    end

    # Owner-private portfolio/FAQ review only. No external disclosure or
    # provider request follows from building or previewing this packet.
    def adaptive_portfolio_faq_context!(source_digest:, base_revision:, case_ids:, service_ids:, policy_ids:)
      GuidedDiscovery::PortfolioFaqContext.build(**adaptive_portfolio_faq_basis!(
        source_digest: source_digest, base_revision: base_revision, case_ids: case_ids,
        service_ids: service_ids, policy_ids: policy_ids))
    rescue GuidedDiscovery::PortfolioFaqContext::Invalid => error
      raise Invalid, error.message
    end

    def adaptive_portfolio_faq_basis!(source_digest:, base_revision:, case_ids:, service_ids:, policy_ids:, evidence_case_ids: [])
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        require_adaptive!(row)
        portfolio_basis(context, row, case_ids, service_ids, policy_ids, evidence_case_ids)
      end
    rescue GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    def historical_adaptive_portfolio_faq_basis!(source_digest:, base_revision:, case_ids:, service_ids:, policy_ids:, evidence_case_ids: [])
      scoped do |context, current|
        check_source!(context, current, source_digest)
        require_adaptive!(current)
        unless base_revision.is_a?(Integer) && base_revision.positive? && base_revision <= current.version
          raise Conflict, "Invalid historical portfolio FAQ revision"
        end
        row = @profile.professional_discovery_revisions.find_by(version: base_revision, author_id: @owner.id)
        unless row && row.source_digest == source_digest && row.expected_digest == row.digest
          raise Conflict, "Historical portfolio FAQ source changed"
        end
        require_adaptive!(row)
        basis = portfolio_basis(context, row, case_ids, service_ids, policy_ids, evidence_case_ids)
        if evidence_case_ids.present?
          live = portfolio_basis(context, current, case_ids, service_ids, policy_ids, evidence_case_ids)
          raise Conflict, "Private excerpt authorization changed" unless live[:evidence] == basis[:evidence]
        end
        basis
      end
    rescue GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    def portfolio_basis(context, row, case_ids, service_ids, policy_ids, evidence_case_ids)
      sources = adaptive_sources(context, row)
      basis = { plan: row.payload, sources: sources, source_revision: row.version,
        source_digest: row.source_digest, revision_digest: row.digest,
        case_ids: case_ids, service_ids: service_ids, policy_ids: policy_ids }
      unless evidence_case_ids == []
        require_case_artifact_pilot!
        unless evidence_case_ids.is_a?(Array) && evidence_case_ids.size == 1 &&
            evidence_case_ids.all? { |id| id.is_a?(String) && case_ids.is_a?(Array) && case_ids.include?(id) } &&
            service_ids == [] && policy_ids == []
          raise Invalid, "Private excerpt requires an explicitly selected case-only review"
        end
        id = evidence_case_ids.sole
        excerpt = GuidedDiscovery::CaseArtifact.authorized_excerpt(plan: row.payload, sources: sources, profile: @profile, case_id: id)
        raise Invalid, "Current private excerpt authorization required" unless excerpt
        basis[:evidence] = { id => excerpt }
      end
      basis
    end
    private :portfolio_basis

    def preview_adaptive_portfolio_faq!(source_digest:, base_revision:, case_ids:, service_ids:, policy_ids:, expected_digest:, proposal:)
      GuidedDiscovery::PortfolioFaqContext.preview(**adaptive_portfolio_faq_basis!(
        source_digest: source_digest, base_revision: base_revision, case_ids: case_ids,
        service_ids: service_ids, policy_ids: policy_ids), expected_digest: expected_digest, proposal: proposal)
    rescue GuidedDiscovery::PortfolioFaqContext::Invalid => error
      raise Invalid, error.message
    end

    # Internal bounded opportunity protocol. Resolve all inputs from the
    # current owner revision; preview cannot apply, publish or reserve spend.
    def adaptive_opportunity_context!(source_digest:, base_revision:, skill_ids:)
      GuidedDiscovery::OpportunityContext.build(**adaptive_opportunity_basis!(
        source_digest: source_digest, base_revision: base_revision, skill_ids: skill_ids))
    rescue GuidedDiscovery::OpportunityContext::Invalid => error
      raise Invalid, error.message
    end

    # Trusted server-only basis; never transmit the full plan to a provider.
    def adaptive_opportunity_basis!(source_digest:, base_revision:, skill_ids:)
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        require_adaptive!(row)
        { plan: row.payload, sources: adaptive_sources(context, row), source_revision: row.version,
          source_digest: source_digest, revision_digest: row.digest, skill_ids: skill_ids }
      end
    rescue GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    # Rebuild the original paid input from its immutable owner revision.
    def historical_adaptive_opportunity_basis!(source_digest:, base_revision:, skill_ids:)
      scoped do |context, current|
        check_source!(context, current, source_digest)
        require_adaptive!(current)
        unless base_revision.is_a?(Integer) && base_revision.positive? && base_revision <= current.version
          raise Conflict, "Invalid historical opportunity revision"
        end
        row = @profile.professional_discovery_revisions.find_by(version: base_revision, author_id: @owner.id)
        unless row && row.source_digest == source_digest && row.expected_digest == row.digest
          raise Conflict, "Historical opportunity source changed"
        end
        require_adaptive!(row)
        { plan: row.payload, sources: adaptive_sources(context, row), source_revision: row.version,
          source_digest: source_digest, revision_digest: row.digest, skill_ids: skill_ids }
      end
    rescue GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    def preview_adaptive_opportunities!(source_digest:, base_revision:, skill_ids:, expected_digest:, proposal:)
      GuidedDiscovery::OpportunityContext.preview(**adaptive_opportunity_basis!(
        source_digest: source_digest, base_revision: base_revision, skill_ids: skill_ids),
        expected_digest: expected_digest, proposal: proposal)
    rescue GuidedDiscovery::OpportunityContext::Invalid => error
      raise Invalid, error.message
    end

    # Provider input only; no charge, persistence, or HTTP call. Never
    # expose the full private plan or a caller-selected source map.
    def adaptive_provider_context!(source_digest:, base_revision:)
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        require_adaptive!(row)
        sources = adaptive_sources(context, row)
        context.fetch("sources").each do |source|
          sources.fetch(source.fetch("id"))["facts"] = source.fetch("facts")
        end
        GuidedDiscovery::AdaptiveContext.build(plan: row.payload, sources: sources,
          source_revision: row.version, source_digest: source_digest, revision_digest: row.digest)
      end
    rescue GuidedDiscovery::AdaptiveContext::Invalid, GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    # Private preflight and preview for typed extraction from classified
    # saved V2 answers. Both resolve current authorized state; no caller
    # supplies a plan/source map or applies extracted values.
    def adaptive_evidence_context!(source_digest:, base_revision:, question_ids:)
      GuidedDiscovery::AdaptiveEvidenceContext.build(**adaptive_extraction_basis!(
        source_digest: source_digest, base_revision: base_revision, question_ids: question_ids))
    rescue GuidedDiscovery::AdaptiveEvidenceContext::Invalid, GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    # Trusted internal adapter only. Capture the exact authorized validation
    # basis before network I/O, so a later source edit cannot erase billing.
    # Never send this full basis to the provider or browser.
    def adaptive_extraction_basis!(source_digest:, base_revision:, question_ids:)
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        require_adaptive!(row)
        { plan: row.payload, sources: adaptive_sources(context, row), source_revision: row.version,
          source_digest: source_digest, revision_digest: row.digest, question_ids: question_ids }
      end
    rescue GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    # Server-selected current answer batch. The caller never supplies source
    # IDs for the default workflow; exact reviewed source digests determine
    # what is still eligible, in stable interview order.
    def eligible_adaptive_evidence_question_ids!(source_digest:, base_revision:)
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        require_adaptive!(row)
        eligible_answer_ids(row.payload, adaptive_sources(context, row))
      end
    rescue GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    # Internal historical packet reconstruction for the paid adapter only.
    # Current owner and professional source must still match; never recover
    # across a changed source digest or accept historical browser payloads.
    def historical_adaptive_extraction_basis!(source_digest:, base_revision:, question_ids:)
      scoped do |context, current|
        check_source!(context, current, source_digest)
        require_adaptive!(current)
        unless base_revision.is_a?(Integer) && base_revision.positive? && base_revision <= current.version
          raise Conflict, "Invalid historical extraction revision"
        end
        row = @profile.professional_discovery_revisions.find_by(version: base_revision, author_id: @owner.id)
        unless row && row.source_digest == source_digest && row.expected_digest == row.digest
          raise Conflict, "Historical extraction source changed"
        end
        require_adaptive!(row)
        { plan: row.payload, sources: adaptive_sources(context, row), source_revision: row.version,
          source_digest: source_digest, revision_digest: row.digest, question_ids: question_ids }
      end
    rescue GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    def preview_adaptive_extraction!(source_digest:, base_revision:, question_ids:, expected_digest:, proposal:)
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        require_adaptive!(row)
        GuidedDiscovery::AdaptiveEvidenceContext.preview(plan: row.payload, sources: adaptive_sources(context, row),
          source_revision: row.version, source_digest: source_digest, revision_digest: row.digest,
          question_ids: question_ids, expected_digest: expected_digest, proposal: proposal)
      end
    rescue GuidedDiscovery::AdaptiveEvidenceContext::Invalid, GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    # Apply only the exact settled extraction's proposed values. The caller
    # supplies decisions, not candidates, source maps, entity labels or facts.
    # A single immutable revision records all decisions, even an empty result.
    def apply_adaptive_extraction!(source_digest:, base_revision:, question_ids:, expected_digest:, decisions:, confirmation:, recovery_request_digest: nil)
      unless confirmation == true && expected_digest.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(expected_digest) &&
          question_ids.is_a?(Array) && question_ids.all? { |id| id.is_a?(String) } &&
          question_ids.size.between?(1, GuidedDiscovery::AdaptiveEvidenceContext::MAX_ANSWERS) &&
          question_ids.uniq == question_ids &&
          (recovery_request_digest.nil? || (recovery_request_digest.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(recovery_request_digest))) &&
          decisions.is_a?(Hash) &&
          decisions.keys.all? { |id| id.is_a?(String) } && decisions.values.all? { |decision| %w[accept reject].include?(decision) }
        raise Invalid, "Explicit extraction review required"
      end
      arguments = [question_ids.sort, expected_digest, decisions]
      arguments << recovery_request_digest if recovery_request_digest
      adaptive_change!(source_digest, base_revision, "apply_extraction", arguments) do |row, sources|
        preview = AdaptiveEvidenceExtraction.new(owner: @owner, profile: @profile).recover!(
          source_digest: source_digest, base_revision: base_revision, question_ids: question_ids,
          recovery_request_digest: recovery_request_digest)
        raise Conflict, "Extraction preview changed" unless preview.fetch("digest") == expected_digest
        draft = preview.fetch("draft")
        facts = draft.fetch("candidates")
        entities = preview.fetch("entity_proposals")
        source_dispositions = preview.fetch("source_dispositions", [])
        expected_ids = (facts + entities + source_dispositions).map { |candidate| candidate.fetch("id") }
        raise Invalid, "Review every extraction proposal and source disposition" unless decisions.keys.sort == expected_ids.sort
        accepted_entities = entities.select { |entity| decisions.fetch(entity.fetch("id")) == "accept" }
        declarations = accepted_entities.map do |entity|
          { "kind" => entity.fetch("kind"), "label" => entity.fetch("label"),
            "source_ids" => entity.fetch("source_refs").map { |source| source.fetch("id") } }
        end
        # First review facts against the original exact draft registry, then
        # register accepted identities. Registration is not inventory approval.
        candidate = row.payload
        if facts.any?
          fact_decisions = facts.to_h { |fact| [fact.fetch("id"), decisions.fetch(fact.fetch("id"))] }
          candidate = GuidedDiscovery::AdaptivePlan.apply_review(candidate, draft: draft, sources: sources,
            expected_digest: draft.fetch("digest"), actor_id: @owner.id, decisions: fact_decisions)
        end
        candidate = GuidedDiscovery::AdaptivePlan.register(candidate, declarations: declarations, sources: sources) if declarations.any?
        reviews = candidate.fetch("extraction_reviews", {}).dup
        packet_digest = preview.fetch("packet_digest")
        raise Conflict, "Extraction already reviewed" if reviews.key?(packet_digest)
        reviews[packet_digest] = { "preview_digest" => expected_digest, "base_revision" => base_revision,
          "revision_digest" => row.digest, "actor_id" => @owner.id,
          "answer_refs" => question_ids.sort.map { |id| { "id" => id, "digest" => sources.fetch(id).fetch("digest") } },
          "decisions" => GuidedDiscovery::Plan.canonical(decisions) }
        if source_dispositions.any?
          reviews.fetch(packet_digest)["source_dispositions"] = source_dispositions.map do |disposition|
            disposition.merge("decision" => decisions.fetch(disposition.fetch("id")), "actor_id" => @owner.id)
          end
        end
        if preview.key?("recovered_from")
          reviews.fetch(packet_digest)["recovered_from"] = preview.fetch("recovered_from")
        end
        candidate.merge("extraction_reviews" => reviews)
      end
    rescue AdaptiveEvidenceExtraction::Unavailable
      raise Invalid, "No valid current extraction to review"
    end

    # Bounded current private compiler input. No writes, cost or readiness
    # approval; the caller only selects retained candidate IDs.
    def adaptive_commercial_handoff!(source_digest:, base_revision:, candidate_ids:)
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        require_adaptive!(row)
        CommercialCandidateHandoff.new(owner: @owner, profile: @profile).build(
          plan: row.payload, source_digest: source_digest, base_revision: row.version,
          revision_digest: row.digest, candidate_ids: candidate_ids)
      end
    rescue CommercialCandidateHandoff::Invalid => error
      raise Invalid, error.message
    end

    # Private commercial review: recover from the ledger, require every
    # explicit decision, and append one immutable revision. Never treat a
    # provider hypothesis as confirmed professional evidence.
    def apply_adaptive_commercial_review!(source_digest:, base_revision:, kind:, selection:, expected_digest:, decisions:, confirmation:)
      keys = case kind
      when "services" then %w[skill_ids]
      when "portfolio_faq" then selection.is_a?(Hash) && selection.key?("evidence_case_ids") ? %w[case_ids evidence_case_ids policy_ids service_ids] : %w[case_ids policy_ids service_ids]
      else []
      end
      unless confirmation == true && keys.any? && selection.is_a?(Hash) &&
          selection.keys.all? { |key| key.is_a?(String) } && selection.keys.sort == keys &&
          selection.values.all? { |ids| ids.is_a?(Array) && ids.size <= 8 &&
            ids.all? { |id| id.is_a?(String) && id.length <= 200 } && ids.uniq == ids } &&
          expected_digest.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(expected_digest) &&
          decisions.is_a?(Hash) && decisions.size <= GuidedDiscovery::CommercialReview::MAX_DECISIONS &&
          decisions.keys.all? { |id| id.is_a?(String) && id.length <= 200 } &&
          decisions.values.all? { |decision| %w[accept reject].include?(decision) }
        raise Invalid, "Explicit commercial review required"
      end
      normalized = selection.transform_values(&:sort)
      adaptive_change!(source_digest, base_revision, "commercial_review", [kind, normalized, expected_digest, decisions]) do |row, _sources|
        adapter = kind == "services" ? AdaptiveOpportunityGeneration : AdaptivePortfolioFaqGeneration
        settled = adapter.new(owner: @owner, profile: @profile).recover_for_review!(
          source_digest: source_digest, base_revision: base_revision, **normalized.symbolize_keys)
        raise Conflict, "Commercial preview changed" unless settled.dig("preview", "digest") == expected_digest
        GuidedDiscovery::CommercialReview.apply(plan: row.payload, settled: settled,
          expected_digest: expected_digest, decisions: decisions, actor_id: @owner.id,
          source_digest: source_digest, base_revision: base_revision, revision_digest: row.digest)
      end
    rescue AdaptiveOpportunityGeneration::Unavailable, GuidedDiscovery::CommercialReview::Invalid => error
      raise Invalid, error.message
    end

    # Read-only exact replacement preview. Run the same pure transition as
    # apply under the current owner/profile lock, without persisting it.
    def preview_adaptive_commercial_replacement!(source_digest:, base_revision:, candidate_id:, review_request_digest:)
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        require_adaptive!(row)
        retained = row.payload.fetch("commercial_candidates", {})[candidate_id]
        digest = row.payload.dig("commercial_reviews", review_request_digest, "decisions", candidate_id, "candidate_digest")
        unless retained && digest.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(digest)
          raise Invalid, "No matching reviewed replacement"
        end
        old_digest = retained.fetch("candidate_digest")
        updated = commercial_replacement_plan!(row, source_digest, base_revision, candidate_id,
          old_digest, review_request_digest, digest)
        replacement = updated.fetch("commercial_candidates").fetch(candidate_id)
        { "candidate_id" => candidate_id, "kind" => replacement.fetch("group"),
          "expected_candidate_digest" => old_digest, "review_request_digest" => review_request_digest,
          "expected_replacement_digest" => digest, "candidate" => replacement.fetch("candidate") }
      end
    rescue GuidedDiscovery::CommercialReview::Invalid => error
      raise Invalid, error.message
    end

    # Explicit owner-only lifecycle commands; no caller-supplied candidate content.
    def replace_adaptive_commercial_candidate!(source_digest:, base_revision:, candidate_id:, expected_candidate_digest:,
      review_request_digest:, expected_replacement_digest:, confirmation:)
      unless confirmation == true && candidate_id.is_a?(String) && candidate_id.length.between?(1, 200) &&
          [expected_candidate_digest, review_request_digest, expected_replacement_digest].all? { |value|
            value.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(value) }
        raise Invalid, "Explicit commercial replacement required"
      end
      adaptive_change!(source_digest, base_revision, "commercial_candidate_replace",
          [candidate_id, expected_candidate_digest, review_request_digest, expected_replacement_digest]) do |row, _sources|
        commercial_replacement_plan!(row, source_digest, base_revision, candidate_id,
          expected_candidate_digest, review_request_digest, expected_replacement_digest)
      end
    rescue GuidedDiscovery::CommercialReview::Invalid => error
      raise Invalid, error.message
    end

    def revoke_adaptive_commercial_candidate!(source_digest:, base_revision:, candidate_id:, expected_candidate_digest:, confirmation:)
      unless confirmation == true && candidate_id.is_a?(String) && candidate_id.length.between?(1, 200) &&
          expected_candidate_digest.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(expected_candidate_digest)
        raise Invalid, "Explicit commercial revocation required"
      end
      adaptive_change!(source_digest, base_revision, "commercial_candidate_revoke", [candidate_id, expected_candidate_digest]) do |row, _sources|
        GuidedDiscovery::CommercialReview.revoke(plan: row.payload, candidate_id: candidate_id,
          expected_candidate_digest: expected_candidate_digest, actor_id: @owner.id, source_digest: source_digest,
          base_revision: base_revision, revision_digest: row.digest)
      end
    rescue GuidedDiscovery::CommercialReview::Invalid => error
      raise Invalid, error.message
    end

    # The UI may display this exact digest for a separate whole-registry
    # confirmation. Preview itself does not approve facts or incur spend.
    def preview_adaptive_inventory!(source_digest:, base_revision:, kind:, entity_ids:, question_ids:)
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        require_adaptive!(row)
        sources = adaptive_sources(context, row)
        GuidedDiscovery::AdaptivePlan.inventory_draft(row.payload, kind: kind, entity_ids: entity_ids,
          question_ids: question_ids, sources: sources, source_revision: row.version,
          source_digest: source_digest, revision_digest: row.digest)
      end
    rescue GuidedDiscovery::AdaptivePlan::Invalid, GuidedDiscovery::EvidenceReview::Invalid,
        GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    def confirm_adaptive_inventory!(source_digest:, base_revision:, kind:, entity_ids:, question_ids:, expected_digest:, confirmation:)
      unless confirmation == true && expected_digest.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(expected_digest) &&
          entity_ids.is_a?(Array) && entity_ids.all? { |id| id.is_a?(String) } &&
          question_ids.is_a?(Array) && question_ids.all? { |id| id.is_a?(String) }
        raise Invalid, "Explicit inventory review required"
      end
      adaptive_change!(source_digest, base_revision, "confirm_inventory",
          [kind, entity_ids.sort, question_ids.sort, expected_digest]) do |row, sources|
        draft = GuidedDiscovery::AdaptivePlan.inventory_draft(row.payload, kind: kind, entity_ids: entity_ids,
          question_ids: question_ids, sources: sources, source_revision: row.version,
          source_digest: source_digest, revision_digest: row.digest)
        raise Conflict, "Inventory preview changed" unless draft.fetch("digest") == expected_digest
        GuidedDiscovery::AdaptivePlan.confirm_inventory(row.payload, draft: draft, sources: sources,
          expected_digest: expected_digest, actor_id: @owner.id)
      end
    end

    def register_adaptive_entities!(source_digest:, base_revision:, declarations:, confirmation:)
      raise Invalid, "Explicit entity declaration required" unless confirmation == true
      adaptive_change!(source_digest, base_revision, "register_entities", declarations) do |row, sources|
        GuidedDiscovery::AdaptivePlan.register(row.payload, declarations: declarations, sources: sources)
      end
    end

    def save_adaptive_review!(source_digest:, base_revision:, candidates:, expected_digest:, decisions:, confirmation:)
      raise Invalid, "Explicit evidence review required" unless confirmation == true
      adaptive_change!(source_digest, base_revision, "review", [candidates, expected_digest, decisions]) do |row, sources|
        draft = GuidedDiscovery::AdaptivePlan.draft(row.payload, candidates: candidates, sources: sources,
          source_revision: row.version, source_digest: source_digest, revision_digest: row.digest)
        GuidedDiscovery::AdaptivePlan.apply_review(row.payload, draft: draft, sources: sources,
          expected_digest: expected_digest, actor_id: @owner.id, decisions: decisions)
      end
    end

    def revoke_adaptive_review!(source_digest:, base_revision:, candidate_id:, confirmation:)
      raise Invalid, "Explicit evidence rejection required" unless confirmation == true
      adaptive_change!(source_digest, base_revision, "revoke_review", candidate_id) do |row, _sources|
        GuidedDiscovery::AdaptivePlan.revoke(row.payload, candidate_id: candidate_id, actor_id: @owner.id)
      end
    end

    # Trusted server adapter only. No browser route accepts model proposals.
    def append_adaptive_round!(source_digest:, base_revision:, proposal:)
      adaptive_change!(source_digest, base_revision, "append_round", proposal) do |row, sources|
        GuidedDiscovery::AdaptivePlan.append(row.payload, proposal: proposal, sources: sources,
          source_revision: row.version, source_digest: source_digest)
      end
    end

    def save_adaptive_answer!(source_digest:, base_revision:, question_id:, selected:, note:, assessments: nil, conditions: nil)
      arguments = [question_id, selected, note]
      # Preserve exact replay digests of legacy saves without assessments.
      arguments << assessments unless assessments.nil?
      # A named extension cannot collide with historical assessment-only requests.
      arguments << { "choice_conditions" => conditions } unless conditions.nil?
      adaptive_change!(source_digest, base_revision, "answer", arguments) do |row, _sources|
        GuidedDiscovery::AdaptivePlan.answer(row.payload, question_id: question_id, selected: selected,
          note: note, assessments: assessments, conditions: conditions)
      end
    end

    # Historical reads never rebind old answers to the current professional
    # context. Return only this owner's exact immutable revision.
    def historical_revision!(id:)
      authorize!
      raise ActiveRecord::RecordNotFound unless id.is_a?(Integer) && id.positive?
      row = @profile.professional_discovery_revisions.where(author_id: @owner.id).find(id)
      raise Conflict, "Discovery history integrity failure" unless row.expected_digest == row.digest
      row
    end

    # A bounded metadata-only page, not a duplicate answer store.
    def history(before_version: nil)
      authorize!
      scope = @profile.professional_discovery_revisions.where(author_id: @owner.id)
      if before_version
        raise ActiveRecord::RecordNotFound unless before_version.is_a?(Integer) && before_version.positive?
        scope = scope.where("version < ?", before_version)
      end
      scope.order(version: :desc).limit(31).pluck(:id, :version, :created_at)
    end

    # Explicitly rebase an outdated draft. Preserve its immutable history and
    # monotonically increasing question IDs; never silently transfer answers
    # or proposals from a source that is no longer current.
    def refresh_stale!(source_digest:, base_revision:)
      scoped do |context, row|
        raise Invalid, "Adaptive refresh requires explicit revalidation" if adaptive?(row)
        unless row && source_digest == context.fetch("digest") && base_revision.is_a?(Integer) &&
            base_revision == row.version && row.source_digest != source_digest
          raise Conflict, "No matching stale discovery"
        end
        plan = GuidedDiscovery::Plan.empty(locale: row.payload.fetch("locale")).merge(
          "next_id" => row.payload.fetch("next_id"),
          "source_manifest" => context.fetch("sources").map { |source| source.except("facts") },
          "supersedes_revision" => row.version)
        persist!(row, context, plan)
      end
    rescue GuidedDiscovery::Plan::Invalid => error
      raise Invalid, error.message
    end

    # Free preview of the exact stale revision and current source manifest.
    # Only independently valid saved answers are eligible for explicit reuse.
    # Neither preview nor revalidation approves a fact or changes old history.
    def preview_adaptive_revalidation!(source_digest:, base_revision:)
      scoped do |context, row|
        check_stale_adaptive!(context, row, source_digest, base_revision)
        adaptive_revalidation_preview(context, row)
      end
    rescue GuidedDiscovery::AdaptivePlan::Invalid, GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    def revalidate_adaptive_sources!(source_digest:, base_revision:, expected_digest:, retain_answer_ids:, confirmation:)
      unless confirmation == true && expected_digest.is_a?(String) && GuidedDiscovery::Quality::SHA.match?(expected_digest) &&
          retain_answer_ids.is_a?(Array) && retain_answer_ids.all? { |id| id.is_a?(String) } &&
          retain_answer_ids.uniq == retain_answer_ids
        raise Invalid, "Explicit source revalidation required"
      end
      scoped do |context, row|
        require_adaptive!(row)
        raise Conflict, "Professional source changed" unless context.fetch("digest") == source_digest
        command = GuidedDiscovery::Plan.digest(["revalidate_sources", source_digest, base_revision, expected_digest, retain_answer_ids.sort])
        next row if adaptive_replay?(row, base_revision, command) && row.source_digest == source_digest
        check_stale_adaptive!(context, row, source_digest, base_revision)
        preview = adaptive_revalidation_preview(context, row)
        raise Conflict, "Revalidation preview changed" unless preview.fetch("digest") == expected_digest
        unless (retain_answer_ids - preview.fetch("eligible_answer_ids")).empty?
          raise Invalid, "Answer requires new discovery"
        end
        candidate = GuidedDiscovery::AdaptivePlan.revalidate_sources(row.payload,
          source_manifest: preview.fetch("source_manifest"), retain_answer_ids: retain_answer_ids)
        unless candidate.fetch("answers").keys.sort == retain_answer_ids.sort
          raise Invalid, "Retained answers require their selected dependencies"
        end
        # Validate the new source projection before persisting. Old entity,
        # typed review and extraction bindings are not rewritten to match it.
        GuidedDiscovery::AdaptivePlan.legacy_sources(candidate, source_digest: source_digest)
        persist!(row, context, candidate.merge("supersedes_revision" => row.version,
          "last_adaptive_command" => command, "source_revalidation" => {
            "previous_source_digest" => row.source_digest, "previous_revision_digest" => row.digest,
            "preview_digest" => expected_digest, "actor_id" => @owner.id,
            "retained_answer_ids" => retain_answer_ids.sort }))
      end
    rescue GuidedDiscovery::AdaptivePlan::Invalid, GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    def generation_context!(source_digest:, base_revision:, locale:)
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        plan = row&.payload || GuidedDiscovery::Plan.empty(locale: locale)
        raise Invalid, "Locale has changed" unless plan.fetch("locale") == locale
        progress = GuidedDiscovery::Plan.progress(plan)
        raise Invalid, "Discovery cannot continue" if progress.fetch("remaining").positive? || progress.fetch("generation_complete")
        { "plan" => plan, "sources" => context.fetch("sources"), "source_digest" => source_digest,
          "base_revision" => base_revision }
      end
    rescue GuidedDiscovery::Plan::Invalid => error
      raise Invalid, error.message
    end

    # Accepts a validated provider-shaped candidate from trusted server code.
    # No browser-supplied plan application route. Source identity and base
    # revision must have been captured before generation by the caller.
    def append_round!(source_digest:, base_revision:, locale:, proposal:)
      scoped do |context, row|
        check_current!(context, row, source_digest, base_revision)
        plan = row&.payload || GuidedDiscovery::Plan.empty(locale: locale).merge(
          "source_manifest" => context.fetch("sources").map { |source| source.except("facts") })
        raise Invalid, "Locale has changed" unless plan.fetch("locale") == locale
        candidate = GuidedDiscovery::Plan.append(plan, proposal: proposal,
          source_ids: context.fetch("sources").map { |source| source.fetch("id") })
        persist!(row, context, candidate)
      end
    rescue GuidedDiscovery::Plan::Invalid => error
      raise Invalid, error.message
    end

    def save_answer!(source_digest:, base_revision:, question_id:, selected:, note:)
      scoped do |context, row|
        raise Conflict, "No discovery plan" unless row
        check_source!(context, row, source_digest)
        candidate = GuidedDiscovery::Plan.answer(row.payload, question_id: question_id, selected: selected, note: note)
        # Exact no-op and immediate identical replay are free; stale edits fail.
        if base_revision.is_a?(Integer) && candidate == row.payload && [row.version, row.version - 1].include?(base_revision)
          next row
        end
        raise Conflict, "Discovery revision changed" unless base_revision.is_a?(Integer) && base_revision == row.version
        persist!(row, context, candidate)
      end
    rescue GuidedDiscovery::Plan::Invalid => error
      raise Invalid, error.message
    end

    private

    def commercial_replacement_plan!(row, source_digest, base_revision, candidate_id,
      expected_candidate_digest, review_request_digest, expected_replacement_digest)
      review = row.payload.fetch("commercial_reviews", {})[review_request_digest]
      unless review && review["actor_id"] == @owner.id &&
          review.dig("decisions", candidate_id)&.values_at("decision", "outcome", "candidate_digest") ==
            ["accept", "existing_preserved", expected_replacement_digest]
        raise Invalid, "No matching reviewed replacement"
      end
      preview = CommercialCandidateHandoff.new(owner: @owner, profile: @profile).recover(
        review_request_digest, review.fetch("operation"), source_digest, base_revision)
      raise Invalid, "Replacement is no longer current" unless preview
      GuidedDiscovery::CommercialReview.replace(plan: row.payload, preview: preview, candidate_id: candidate_id,
        expected_candidate_digest: expected_candidate_digest, review_request_digest: review_request_digest,
        expected_replacement_digest: expected_replacement_digest, actor_id: @owner.id, source_digest: source_digest,
        base_revision: base_revision, revision_digest: row.digest)
    end

    def check_stale_adaptive!(context, row, source_digest, base_revision)
      require_adaptive!(row)
      unless source_digest == context.fetch("digest") && base_revision.is_a?(Integer) &&
          base_revision == row.version && row.source_digest != source_digest
        raise Conflict, "No matching stale adaptive discovery"
      end
    end

    def adaptive_revalidation_preview(context, row)
      GuidedDiscovery::AdaptivePlan.legacy_sources(row.payload, source_digest: row.source_digest)
      manifest = context.fetch("sources").map { |source| source.except("facts") }
      all_ids = row.payload.fetch("answers").keys.sort
      eligible = GuidedDiscovery::AdaptivePlan.revalidate_sources(row.payload, source_manifest: manifest,
        retain_answer_ids: all_ids)
      eligible_ids = eligible.fetch("answers").keys.sort
      kept_cards = eligible.fetch("questions").map { |card| card.fetch("id") }
      preview = { "version" => "adaptive_source_revalidation_v1", "source_digest" => context.fetch("digest"),
        "previous_source_digest" => row.source_digest, "base_revision" => row.version, "revision_digest" => row.digest,
        "source_manifest" => manifest, "eligible_answer_ids" => eligible_ids,
        "invalidated_answer_ids" => all_ids - eligible_ids,
        "invalidated_question_ids" => row.payload.fetch("questions").map { |card| card.fetch("id") } - kept_cards }
      preview.merge("digest" => GuidedDiscovery::Plan.digest(preview))
    end

    def typed_evidence_draft(context, row, candidates)
      raise Invalid, "No saved discovery revision" unless row
      if adaptive?(row)
        sources = adaptive_sources(context, row)
        draft = GuidedDiscovery::AdaptivePlan.draft(row.payload, candidates: candidates, sources: sources,
          source_revision: row.version, source_digest: context.fetch("digest"), revision_digest: row.digest)
        return [draft, sources]
      end
      sources = GuidedDiscovery::AnswerSources.build(plan: row.payload, source_digest: context.fetch("digest"))
        .to_h { |source| [source.fetch("id"), source] }
      context.fetch("sources").each do |source|
        sources[source.fetch("id")] = { "kind" => "professional_context_snapshot", "active" => true,
          "digest" => source.fetch("digest") }
      end
      # Entity discovery/typed inventory persistence belongs to the v2 runner.
      # The legacy read-only bridge must not invent an entity registry.
      draft = GuidedDiscovery::EvidenceReview.prepare(entities: [], candidates: candidates, sources: sources,
        source_revision: row.version, source_digest: context.fetch("digest"), revision_digest: row.digest)
      [draft, sources]
    end

    def adaptive?(row)
      row&.payload&.fetch("version", nil) == GuidedDiscovery::AdaptivePlan::VERSION
    end

    def require_adaptive!(row)
      raise Invalid, "No adaptive draft" unless adaptive?(row)
    end

    def adaptive_replay?(row, base_revision, command)
      adaptive?(row) && base_revision.is_a?(Integer) && base_revision == row.version - 1 &&
        row.payload["last_adaptive_command"] == command
    end

    def adaptive_change!(source_digest, base_revision, operation, arguments)
      scoped do |context, row|
        check_source!(context, row, source_digest)
        require_adaptive!(row)
        command = GuidedDiscovery::Plan.digest([operation, source_digest, base_revision, arguments])
        next row if adaptive_replay?(row, base_revision, command)
        check_current!(context, row, source_digest, base_revision)
        candidate = yield row, adaptive_sources(context, row)
        next row if candidate == row.payload
        persist!(row, context, candidate.merge("last_adaptive_command" => command))
      end
    rescue GuidedDiscovery::AdaptivePlan::Invalid, GuidedDiscovery::EvidenceReview::Invalid, GuidedDiscovery::AnswerSources::Invalid => error
      raise Invalid, error.message
    end

    def adaptive_sources(context, row)
      adaptive_sources_for(context, row.payload)
    end

    def adaptive_identity_sources(context, payload)
      sources = GuidedDiscovery::AdaptivePlan.legacy_sources(payload, source_digest: context.fetch("digest"))
      context.fetch("sources").each do |source|
        sources[source.fetch("id")] = { "kind" => "professional_context_snapshot", "active" => true,
          "digest" => source.fetch("digest") }
      end
      sources.merge!(GuidedDiscovery::CaseDeclaration.sources(payload))
    end

    def adaptive_sources_for(context, payload)
      sources = adaptive_identity_sources(context, payload)
      if Rails.env.test? || Rails.env.development?
        sources.merge!(GuidedDiscovery::CaseArtifact.review_sources(plan: payload, sources: sources, profile: @profile))
      end
      sources
    end

    def eligible_answer_ids(plan, sources)
      reviews = plan.fetch("extraction_reviews", {})
      reviewed_refs = reviews.values.flat_map { |review| Array(review["answer_refs"]) }
        .map { |ref| ref.values_at("id", "digest") }
      answers = plan.fetch("answers")
      plan.fetch("questions").filter_map do |card|
        id = card.fetch("id")
        source = sources[id]
        next unless card["criterion_id"].is_a?(String) && !card["criterion_id"].empty? &&
          answers.key?(id) && source.is_a?(Hash) && source["active"] == true &&
          GuidedDiscovery::Quality::SHA.match?(source["digest"].to_s)
        next if reviewed_refs.include?([id, source.fetch("digest")])
        id
      end.first(GuidedDiscovery::AdaptiveEvidenceContext::MAX_ANSWERS)
    end

    def require_case_artifact_pilot!
      raise ActiveRecord::RecordNotFound unless Rails.env.test? || Rails.env.development?
    end

    def authorize!
      unless @owner&.persisted? && @profile&.persisted? &&
          User.where(id: @owner.id, role: "owner").exists? &&
          Workspace.where(id: @profile.workspace_id, owner_user_id: @owner.id).exists?
        raise ActiveRecord::RecordNotFound
      end
    end

    def scoped
      @profile.with_lock do
        authorize!
        row = ProfessionalDiscoveryRevision.where(professional_profile_id: @profile.id).order(version: :desc).first
        if row && row.expected_digest != row.digest
          raise Conflict, "Discovery history integrity failure"
        end
        yield context, row
      end
    end

    # Fresh, minimum scoped projection. Historical IT answers and corrections
    # bind freshness but are not sent or reinterpreted as current facts.
    # An approved public draft is self-reported, never independently verified.
    def context
      snapshot = @profile.approved_snapshot
      approved = @profile.onboarding_state == "approved" && @profile.professional_capability_corrections.none?
      facts = approved && snapshot ? snapshot.payload.slice("headline", "public_summary_draft", "public_summary") : {}
      sources = if facts.empty?
        []
      else
        [{ "id" => "S-1", "type" => "professional_context_snapshot",
           "record_id" => snapshot.id, "revision" => snapshot.version, "digest" => snapshot.digest,
           "status" => "owner_self_reported", "facts" => facts }]
      end
      identity = [VERSION, @owner.id, @profile.id, @profile.workspace_id, @profile.onboarding_state,
        snapshot&.id, snapshot&.version, snapshot&.digest, @profile.current_answer_digest, sources]
      { "digest" => GuidedDiscovery::Plan.digest(identity), "sources" => sources }
    end

    def check_source!(context, row, digest)
      unless digest.is_a?(String) && digest == context.fetch("digest") && (!row || row.source_digest == digest)
        raise Conflict, "Professional source changed"
      end
    end

    def check_current!(context, row, digest, version)
      check_source!(context, row, digest)
      raise Conflict, "Discovery revision changed" unless version.is_a?(Integer) && version == (row&.version || 0)
    end

    def persist!(row, context, payload)
      if payload.key?("case_associations")
        payload = GuidedDiscovery::CaseAssociations.reconcile(payload, sources: adaptive_identity_sources(context, payload))
      end
      if payload.key?("case_source_links")
        payload = GuidedDiscovery::CaseSourceLink.reconcile(payload, sources: adaptive_sources_for(context, payload))
      end
      if payload.key?("case_artifacts")
        sources = adaptive_sources_for(context, payload)
        payload = GuidedDiscovery::CaseArtifact.reconcile(payload, sources: sources)
        payload = GuidedDiscovery::CaseArtifact.reconcile_ai(payload, sources: sources, profile: @profile)
      end
      revision = ProfessionalDiscoveryRevision.new(professional_profile: @profile, author: @owner,
        version: (row&.version || 0) + 1, source_digest: context.fetch("digest"), payload: payload)
      revision.digest = revision.expected_digest
      revision.save!
      revision
    end
  end
end
