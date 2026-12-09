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
          "progress" => row && GuidedDiscovery::Plan.progress(row.payload) }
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
          "answer_sources" => GuidedDiscovery::AnswerSources.build(
            plan: row&.payload, source_digest: context.fetch("digest"))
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

    def typed_evidence_draft(context, row, candidates)
      raise Invalid, "No saved discovery revision" unless row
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
      revision = ProfessionalDiscoveryRevision.new(professional_profile: @profile, author: @owner,
        version: (row&.version || 0) + 1, source_digest: context.fetch("digest"), payload: payload)
      revision.digest = revision.expected_digest
      revision.save!
      revision
    end
  end
end
