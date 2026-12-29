module GuidedDiscovery
  # Versioned draft state in the existing immutable discovery revision.
  # Legacy answers are retained as context, not imported as confirmed facts.
  # All mutation methods are internal, authorized by the owning service.
  class AdaptivePlan
    class Invalid < StandardError; end
    VERSION = "guided_discovery_v2".freeze
    MAX_ENTITY_BATCH = 24

    def self.start(legacy:, locale:)
      old = legacy || Plan.empty(locale: locale)
      raise Invalid, "Invalid legacy transition" unless old["version"] == Plan::VERSION && old["locale"] == locale
      Plan.progress(old)
      old.slice("locale", "next_id", "questions", "answers", "source_manifest", "supersedes_revision")
        .merge("version" => VERSION, "entities" => [], "reviews" => {}, "attempted_keys" => [])
    rescue Plan::Invalid => error
      raise Invalid, error.message
    end

    def self.legacy_sources(plan, source_digest:)
      require_plan!(plan)
      AnswerSources.build(plan: plan.slice("questions", "answers").merge("version" => Plan::VERSION),
        source_digest: source_digest, adaptive: true).to_h { |source| [source.fetch("id"), source] }
    end

    def self.progress(plan)
      require_plan!(plan)
      questions = plan.fetch("questions")
      answers = plan.fetch("answers")
      { "answered" => answers.size, "total" => questions.size, "remaining" => questions.size - answers.size,
        "unresolved" => answers.values.count { |answer| (answer.fetch("selected") & Plan::ADAPTIVE_SPECIAL).any? || answer.key?("conditions") },
        "remaining_capacity" => nil, "capacity_exhausted" => false, "needs_followup" => true,
        "generation_complete" => false, "reviewable" => false,
        "next_question_id" => questions.find { |card| !answers.key?(card.fetch("id")) }&.fetch("id") }
    end

    # Every question is tied to a current server-selected gap and attempt.
    # A model cannot declare readiness, supply persisted IDs or erase answers.
    def self.append(plan, proposal:, sources:, source_revision:, source_digest:)
      require_plan!(plan)
      raise Invalid, "Unanswered questions" if progress(plan).fetch("remaining").positive?
      current = projection(plan, sources: sources, source_revision: source_revision, source_digest: source_digest)
      targets = current.fetch("planning").fetch("targets")
      unless targets.any? && proposal.is_a?(Hash) && proposal.keys == ["questions"] &&
          proposal["questions"].is_a?(Array) && proposal["questions"].size <= targets.size
        raise Invalid, "Invalid adaptive round"
      end
      by_key = targets.to_h { |target| [target.fetch("attempt_key"), target] }
      used = []
      existing = plan.fetch("questions")
      texts = existing.map { |card| card.fetch("text").strip.downcase }
      answers = plan.fetch("answers")
      next_id = plan.fetch("next_id")
      cards = proposal.fetch("questions").map do |raw|
        unless raw.is_a?(Hash) && raw.keys.all? { |key| key.is_a?(String) } &&
            raw.keys.sort == %w[attempt_key criterion_id multiple options source_ids text] &&
            by_key.key?(raw["attempt_key"]) && by_key.fetch(raw["attempt_key"]).fetch("criterion_id") == raw["criterion_id"] &&
            !used.include?(raw["attempt_key"])
          raise Invalid, "Unknown or repeated gap target"
        end
        # Reuse V1's individual question validator, NOT its aggregate
        # capacity, completion or persisted ID allocation.
        validated = Plan.append(Plan.empty(locale: plan.fetch("locale")),
          proposal: { "questions" => [raw.slice("multiple", "options", "source_ids", "text")] },
          source_ids: sources.reject { |_, source| source.key?("private_case_id") }.keys).fetch("questions").first
        raise Invalid, "Repeated question" if texts.include?(validated.fetch("text").downcase)
        texts << validated.fetch("text").downcase
        used << raw.fetch("attempt_key")
        # Provider citations are optional; the target entity's accepted
        # identity is not. Bind its saved answer sources on the server so
        # correction invalidates this card and its descendants, even when
        # the provider omitted those citations. Keep the provider's citation
        # list unchanged and never attach other entities by proximity.
        dependency_ids = validated.fetch("source_ids") | entity_source_ids(plan, raw.fetch("criterion_id"), sources)
        card = validated.merge("id" => "Q-#{next_id}", "criterion_id" => raw.fetch("criterion_id"),
          "attempt_key" => raw.fetch("attempt_key"),
          "answer_sources" => dependency_ids.select { |id| answers.key?(id) }.sort.to_h { |id| [id, Plan.digest(answers.fetch(id))] })
        if raw.fetch("criterion_id").end_with?(":profession_refs")
          card = bind_profession_options(plan, card, sources)
        end
        next_id += 1
        card
      end
      # Empty output records a no-information attempt for this batch,
      # never completion. A later explicit round may target different gaps.
      attempted = cards.empty? ? by_key.keys : used
      updated = plan.merge("questions" => existing + cards, "next_id" => next_id,
        "attempted_keys" => (plan.fetch("attempted_keys") + attempted).uniq)
      # A settled predecessor result still attaches against its exact old
      # target. Only the newly written revision opts into scoped iteration.
      updated = activate_skill_iteration(updated, sources: sources) if updated.fetch("entities").any? { |entity| entity["kind"] == "skill" }
      activate_profession_links(updated)
    rescue Plan::Invalid => error
      raise Invalid, error.message
    end

    def self.answer(plan, question_id:, selected:, note:, assessments: nil, conditions: nil)
      require_plan!(plan)
      # Reuse the legacy answer validator and transitive card invalidation.
      # Its next_id bound is only a V1 envelope check; keep V2's actual
      # monotonic counter and do not use V1 completion/capacity fields.
      shim = plan.slice("locale", "questions", "answers").merge(
        "version" => Plan::VERSION, "next_id" => 1, "needs_followup" => false)
      card = plan.fetch("questions").find { |row| row.fetch("id") == question_id }
      if card && card["profession_none_option_id"] && selected.is_a?(Array) &&
          selected.include?(card["profession_none_option_id"]) && selected.size > 1
        raise Invalid, "Profession absence is exclusive"
      end
      answered = Plan.answer(shim, question_id: question_id, selected: selected, note: note, assessments: assessments, conditions: conditions, adaptive: true)
      return plan if answered == shim
      retained_ids = answered.fetch("questions").map { |card| card.fetch("id") }
      invalidated_attempts = plan.fetch("questions").filter_map do |card|
        card["attempt_key"] unless retained_ids.include?(card.fetch("id"))
      end
      activate_profession_links(plan.merge("questions" => answered.fetch("questions"), "answers" => answered.fetch("answers"),
        "attempted_keys" => plan.fetch("attempted_keys") - invalidated_attempts))
    rescue Plan::Invalid => error
      raise Invalid, error.message
    end

    # Preserve only cards whose explicit dependencies still exist. A changed
    # global source binding never silently re-confirms typed facts: old review
    # and entity refs remain immutable and projection evaluates their freshness.
    # The caller supplies an explicitly reviewed subset of the old answers.
    def self.revalidate_sources(plan, source_manifest:, retain_answer_ids:)
      require_plan!(plan)
      old_manifest = plan.fetch("source_manifest", [])
      unchanged = source_manifest.select { |source| old_manifest.include?(source) }.map { |source| source.fetch("id") }
      old_answers = plan.fetch("answers")
      old_ids = plan.fetch("questions").map { |card| card.fetch("id") }
      unless retain_answer_ids.is_a?(Array) && retain_answer_ids.all? { |id| id.is_a?(String) } &&
          retain_answer_ids.uniq == retain_answer_ids && (retain_answer_ids - old_answers.keys).empty?
        raise Invalid, "Unknown revalidation answer"
      end
      # Validate historical selections and dependencies rather than copying
      # malformed saved values into a new source revision.
      answers = {}
      retained = plan.fetch("questions").select do |card|
        # A classified entity-specific probe depends on the entity's old
        # source identity even if the model omitted its explicit source IDs.
        # Rebind that entity separately before asking a new targeted probe.
        next false if card["criterion_id"].to_s.split(":").size == 4
        next false unless card.fetch("source_ids").all? { |id| old_ids.include?(id) ? answers.key?(id) : unchanged.include?(id) }
        next false unless card.fetch("answer_sources").all? { |id, digest| answers.key?(id) && Plan.digest(answers.fetch(id)) == digest }
        id = card.fetch("id")
        answers[id] = old_answers.fetch(id) if retain_answer_ids.include?(id)
        true
      end
      kept_ids = retained.map { |card| card.fetch("id") }
      dropped_keys = plan.fetch("questions").filter_map do |card|
        card["attempt_key"] unless kept_ids.include?(card.fetch("id"))
      end
      plan.merge("questions" => retained, "answers" => answers, "source_manifest" => source_manifest,
        "attempted_keys" => plan.fetch("attempted_keys") - dropped_keys)
    end

    # Explicit owner declaration of an identity, not a skill or inventory approval.
    def self.register(plan, declarations:, sources:)
      require_plan!(plan)
      unless declarations.is_a?(Array) && declarations.size.between?(1, MAX_ENTITY_BATCH)
        raise Invalid, "Invalid entity batch"
      end
      registry = plan.fetch("entities").to_h { |entity| [entity.fetch("id"), entity] }
      declarations.each do |row|
        unless row.is_a?(Hash) && row.keys.all? { |key| key.is_a?(String) } && row.keys.sort == %w[kind label source_ids] &&
            Quality::ENTITY_FIELDS.key?(row["kind"]) && text?(row["label"]) &&
            row["source_ids"].is_a?(Array) && row["source_ids"].size.between?(1, EvidenceReview::MAX_REFS) &&
            row["source_ids"].uniq == row["source_ids"] &&
            row["source_ids"].all? { |id| id.is_a?(String) && valid_source?(sources[id]) }
          raise Invalid, "Invalid entity declaration"
        end
        label = row.fetch("label").strip.gsub(/\s+/, " ")
        kind = row.fetch("kind")
        id = entity_identity(kind, label)
        refs = row.fetch("source_ids").sort.map { |source_id| { "id" => source_id, "digest" => sources.fetch(source_id).fetch("digest") } }
        entity = { "id" => id, "kind" => kind, "label" => label, "source_refs" => refs }
        existing = registry[id]
        if existing
          # An existing direct owner declaration is already an identity.
          # Later extraction of the same name may not replace its source.
          next if existing.key?("owner_case_declaration")
          # Retain stable display label; an explicit new declaration can
          # rebind evidence without creating another identity.
          entity["label"] = existing.fetch("label")
          entity["case_draft_version"] = existing.fetch("case_draft_version") if kind == "case" && existing.key?("case_draft_version")
        end
        registry[id] = entity
      end
      updated_entities = registry.values.sort_by { |entity| entity.fetch("id") }
      if updated_entities != plan.fetch("entities") && updated_entities.any? { |entity| entity["kind"] == "skill" }
        # Capture identifiable previous attempts before membership changes.
        # Inventory must still be explicitly reviewed after registration.
        plan = activate_skill_iteration(plan, sources: sources)
      end
      activate_profession_links(plan.merge("entities" => updated_entities))
    end

    def self.entity_identity(kind, label)
      "E-#{Plan.digest([VERSION, kind, label.downcase])}"
    end

    # The user's save is the explicit review of these exact self-reported
    # narrative values. No evidence, sharing rights or inventory acceptance
    # is inferred. The same title cannot silently overwrite an existing case.
    def self.declare_case(plan, declaration:, sources:, source_revision:, source_digest:, revision_digest:, actor_id:)
      require_plan!(plan)
      entity = CaseDeclaration.entity(declaration)
      existing = plan.fetch("entities").find { |item| item.fetch("id") == entity.fetch("id") }
      if existing
        return plan if existing == entity
        raise Invalid, "Case identity already exists"
      end
      updated = plan.merge("entities" => (plan.fetch("entities") + [entity]).sort_by { |item| item.fetch("id") })
      scoped = sources.merge(CaseDeclaration.sources(updated))
      candidates = declaration.fetch("fields").map do |field, value|
        { "criterion_id" => "portfolio:case:#{entity.fetch("id")}:#{field}", "proposed_state" => "confirmed",
          "value" => value, "reason" => nil, "source_ids" => [entity.fetch("source_refs").sole.fetch("id")] }
      end
      return updated if candidates.empty?

      review = draft(updated, candidates: candidates, sources: scoped, source_revision: source_revision,
        source_digest: source_digest, revision_digest: revision_digest)
      apply_review(updated, draft: review, sources: scoped, expected_digest: review.fetch("digest"),
        actor_id: actor_id, decisions: review.fetch("candidates").to_h { |item| [item.fetch("id"), "accept"] })
    end

    # Explicitly expand only this owner-selected current case. Immutable
    # predecessor registries retain their old criteria and paid identities.
    def self.prepare_case_draft(plan, sources:, case_id:)
      require_plan!(plan)
      entity = CaseSourceLink.current_entity!(plan, sources, case_id)
      return plan if entity["case_draft_version"] == Quality::CASE_DRAFT_VERSION

      plan.merge("entities" => plan.fetch("entities").map do |item|
        item.fetch("id") == case_id ? item.merge("case_draft_version" => Quality::CASE_DRAFT_VERSION) : item
      end)
    end

    # A registry of accepted identities is not proof that the owner has
    # reviewed its full membership. Only an explicit whole-kind inventory
    # review can replace the prior inventory assertion.
    def self.inventory_draft(plan, kind:, entity_ids:, question_ids:, sources:, source_revision:, source_digest:, revision_digest:)
      require_plan!(plan)
      field = Quality::INVENTORIES.key(kind)
      unless field && entity_ids.is_a?(Array) && entity_ids.any? &&
          entity_ids.all? { |id| id.is_a?(String) } && entity_ids.uniq == entity_ids &&
          question_ids.is_a?(Array) && question_ids.size.between?(1, EvidenceReview::MAX_REFS) &&
          question_ids.all? { |id| id.is_a?(String) } && question_ids.uniq == question_ids
        raise Invalid, "Explicit complete inventory required"
      end
      criterion_id = "#{Quality::ENTITY_FIELDS.fetch(kind).first}:#{field}"
      registry = plan.fetch("entities").select { |entity| entity.fetch("kind") == kind }
      unless entity_ids.sort == registry.map { |entity| entity.fetch("id") }.sort &&
          registry.all? { |entity| entity.fetch("source_refs").any? &&
            entity.fetch("source_refs").all? { |ref| valid_entity_source?(sources[ref.fetch("id")], entity) &&
              sources.fetch(ref.fetch("id")).fetch("digest") == ref.fetch("digest") } }
        raise Invalid, "Inventory membership or sources changed"
      end
      cards = plan.fetch("questions").to_h { |card| [card.fetch("id"), card] }
      unless question_ids.all? { |id| cards[id] && cards[id]["criterion_id"] == criterion_id &&
          plan.fetch("answers").key?(id) && valid_source?(sources[id]) }
        raise Invalid, "Inventory requires current classified answers"
      end
      draft(plan, candidates: [{ "criterion_id" => criterion_id, "proposed_state" => "confirmed",
        "value" => entity_ids.sort, "reason" => nil, "source_ids" => question_ids.sort }],
        sources: sources, source_revision: source_revision, source_digest: source_digest, revision_digest: revision_digest)
    end

    def self.confirm_inventory(plan, draft:, sources:, expected_digest:, actor_id:)
      require_plan!(plan)
      unless draft.fetch("candidates").size == 1
        raise Invalid, "Expected one inventory candidate"
      end
      candidate = draft.fetch("candidates").first
      id = candidate.fetch("id")
      criterion = candidate.fetch("criterion_id")
      # The server reconstructs this draft from the exact current registry.
      # An explicit new whole-inventory review supersedes only older
      # assertions of that same inventory, never unrelated facts.
      next_plan = apply_review(plan, draft: draft, sources: sources,
        expected_digest: expected_digest, actor_id: actor_id, decisions: { id => "accept" })
      next_plan.fetch("reviews").each do |old_id, review|
        next if old_id == id || review.fetch("decision") == "reject"
        next unless review.fetch("candidate").fetch("criterion_id") == criterion
        next_plan = revoke(next_plan, candidate_id: old_id, actor_id: actor_id)
      end
      next_plan
    end

    def self.draft(plan, candidates:, sources:, source_revision:, source_digest:, revision_digest:)
      require_plan!(plan)
      if candidates.is_a?(Array)
        candidates.each do |candidate|
          next unless candidate.is_a?(Hash) && candidate["criterion_id"].to_s.end_with?(":profession_refs") &&
            candidate["proposed_state"] == "confirmed"
          ids = candidate["source_ids"]
          unless ids.is_a?(Array) && ids.any? && ids.all? { |id| id.is_a?(String) }
            raise Invalid, "Profession relation requires classified selections"
          end
          selected = ids.flat_map do |id|
            card = plan.fetch("questions").find { |row| row.fetch("id") == id }
            raise Invalid, "Profession relation requires classified selections" unless card && card["criterion_id"] == candidate["criterion_id"]
            selection = selected_profession_refs(plan, question_id: id, sources: sources)
            raise Invalid, "Profession relation requires classified selections" if selection.empty?
            selection
          end.uniq.sort
          unless candidate["value"].is_a?(Array) && candidate["value"].all? { |id| id.is_a?(String) } &&
              selected.any? && selected == candidate["value"].sort
            raise Invalid, "Profession relation must match saved selections"
          end
        end
      end
      EvidenceReview.prepare(entities: plan.fetch("entities"), candidates: candidates, sources: sources,
        source_revision: source_revision, source_digest: source_digest, revision_digest: revision_digest)
    end

    def self.apply_review(plan, draft:, sources:, expected_digest:, actor_id:, decisions:)
      require_plan!(plan)
      raise Invalid, "Entity registry changed" unless plan.fetch("entities").map { |entity| Plan.canonical(entity) }.sort_by { |entity| JSON.generate(entity) } == draft.fetch("entities")
      result = EvidenceReview.review(draft: draft, sources: sources, expected_digest: expected_digest,
        actor_id: actor_id, decisions: decisions)
      reviews = plan.fetch("reviews").dup
      facts = result.fetch("facts").each
      draft.fetch("candidates").each do |candidate|
        id = candidate.fetch("id")
        decision = decisions[id]
        fact = decision == "reject" ? nil : facts.next
        # A later batch mentioning an already reviewed candidate cannot
        # silently demote its owner decision. Explicit review may change it.
        next if decision.nil? && reviews.key?(id)
        review_sources = fact ? fact.fetch("source_refs").filter_map do |ref|
          source = result.fetch("sources").fetch(ref.fetch("id"))
          [ref.fetch("id"), source] if source.fetch("kind") == "owner_review"
        end.to_h : {}
        reviews[id] = { "candidate" => candidate, "decision" => decision || "pending",
          "fact" => fact, "review_sources" => review_sources,
          "draft_digest" => expected_digest, "actor_id" => decision ? actor_id : nil }
      end
      if reviews != plan.fetch("reviews") && plan.fetch("entities").any? { |entity| entity["kind"] == "skill" }
        plan = activate_skill_iteration(plan, sources: sources)
      end
      activate_profession_links(plan.merge("reviews" => reviews))
    rescue EvidenceReview::Invalid => error
      raise Invalid, error.message
    end

    # Reject a previously recorded candidate by its exact current identity,
    # even when its old source or inventory can no longer pass prepare().
    # Immutable prior revisions retain the original decision.
    def self.revoke(plan, candidate_id:, actor_id:)
      require_plan!(plan)
      review = plan.fetch("reviews")[candidate_id]
      raise Invalid, "Unknown review candidate" unless review
      return plan if review.fetch("decision") == "reject"
      updated = review.merge("decision" => "reject", "fact" => nil, "review_sources" => {}, "actor_id" => actor_id)
      plan.merge("reviews" => plan.fetch("reviews").merge(candidate_id => updated))
    end

    def self.projection(plan, sources:, source_revision:, source_digest:, carry_scopes: false)
      require_plan!(plan)
      entities = plan.fetch("entities")
      # Re-evaluate against fresh source metadata; never trust a cached score
      # or reanimate a changed/revoked source from a historical review.
      combined = sources.transform_values { |source| source.slice("kind", "digest", "active", "private_case_id", "manual_case_id", "manual_case_values") }
      facts = plan.fetch("reviews").values.filter_map do |review|
        review.fetch("review_sources").each do |id, source|
          raise Invalid, "Review source collision" if combined.key?(id) && combined[id] != source
          combined[id] = source
        end
        review.fetch("fact")
      end
      # An inventory declaration is not reliable if an identity's own
      # source binding is no longer current, even if the inventory fact
      # was reviewed using a different source.
      stale_kinds = entities.reject do |entity|
        entity.fetch("source_refs").all? do |ref|
          source = combined[ref.fetch("id")]
          source && source["active"] == true && source["digest"] == ref.fetch("digest")
        end
      end.map { |entity| entity.fetch("kind") }.uniq
      stale_inventory_ids = Quality::INVENTORIES.filter_map do |field, kind|
        "#{Quality::ENTITY_FIELDS.fetch(kind).first}:#{field}" if stale_kinds.include?(kind)
      end
      stale_entity_ids = entities.reject do |entity|
        entity.fetch("source_refs").all? do |ref|
          source = combined[ref.fetch("id")]
          source && source["active"] == true && source["digest"] == ref.fetch("digest")
        end
      end.map { |entity| entity.fetch("id") }
      entity_by_id = entities.to_h { |entity| [entity.fetch("id"), entity] }
      facts = facts.map do |fact|
        parts = fact.fetch("criterion_id").split(":")
        stale_ref = fact.fetch("source_refs").any? { |ref| !combined[ref.fetch("id")] || combined[ref.fetch("id")]["active"] != true || combined[ref.fetch("id")]["digest"] != ref.fetch("digest") }
        stale_link = false
        if parts.size == 4 && parts.last == "profession_refs" && fact["value"].is_a?(Array)
          endpoints = ([parts[2]] + fact.fetch("value")).map { |id| entity_by_id[id] }
          stale_link = endpoints.any? do |entity|
            !entity || stale_entity_ids.include?(entity.fetch("id")) ||
              entity.fetch("source_refs").any? { |ref| !fact.fetch("source_refs").include?(ref) }
          end
          unless stale_link
            bindings = endpoints.map { |entity| entity.slice("id", "kind", "source_refs") }.sort_by { |entity| entity.fetch("id") }
            stale_link = fact["profession_bindings"] != bindings
          end
        end
        stale = stale_inventory_ids.include?(fact.fetch("criterion_id")) ||
          (parts.size == 4 && stale_entity_ids.include?(parts[2])) || stale_ref || stale_link
        stale ? fact.merge("state" => "stale") : fact
      end
      attempts = plan.fetch("attempted_keys")
      # The alias remains effective only while its original attempt is
      # retained. Existing answer/card invalidation removes that old key.
      aliases = plan.fetch("attempt_scope_aliases", {}).select { |key, _| attempts.include?(key) }
      planning = GapPlanner.plan(entities: entities, facts: facts, sources: combined,
        source_revision: source_revision, source_digest: source_digest, attempted_keys: (attempts + aliases.values).uniq,
        skill_iteration_version: plan["skill_iteration_version"], carry_scopes: carry_scopes)
      { "entities" => entities, "facts" => facts, "sources" => combined,
        "quality" => planning.fetch("quality"), "planning" => planning.reject { |key, _| key == "quality" } }
    rescue Quality::Invalid, GapPlanner::Invalid => error
      raise Invalid, error.message
    end

    def self.require_plan!(plan)
      unless plan.is_a?(Hash) && plan["version"] == VERSION && Plan::LOCALES.include?(plan["locale"]) &&
          plan["questions"].is_a?(Array) && plan["answers"].is_a?(Hash) &&
          plan["next_id"].is_a?(Integer) && plan["next_id"].positive? &&
          plan["entities"].is_a?(Array) && plan["reviews"].is_a?(Hash) && plan["attempted_keys"].is_a?(Array) &&
          [nil, GapPlanner::SKILL_ITERATION_VERSION].include?(plan["skill_iteration_version"]) &&
          plan.fetch("attempt_scope_aliases", {}).is_a?(Hash) &&
          plan.fetch("attempt_scope_aliases", {}).all? { |key, value| key.is_a?(String) && value.is_a?(String) &&
            Quality::SHA.match?(key) && Quality::SHA.match?(value) }
        raise Invalid, "Invalid adaptive draft"
      end
    end
    private_class_method :require_plan!

    def self.text?(value)
      value.is_a?(String) && value.valid_encoding? && !value.strip.empty? &&
        value.length <= 180 && !value.match?(/[\u0000-\u001f\u007f]/)
    end
    private_class_method :text?

    # Compute the old-to-new aliases using exactly the old projection before
    # mutating its inventory/reviews. The revision/digest envelope is not in
    # attempt keys; zero is only an internal evaluation binding, never stored.
    # A read of any historical plan continues to use v1 without migration.
    def self.activate_skill_iteration(plan, sources:)
      return plan if plan["skill_iteration_version"] == GapPlanner::SKILL_ITERATION_VERSION

      aliases = projection(plan, sources: sources, source_revision: 0, source_digest: "0" * 64,
        carry_scopes: true).fetch("planning").fetch("attempt_scope_aliases")
      plan.merge("skill_iteration_version" => GapPlanner::SKILL_ITERATION_VERSION, "attempt_scope_aliases" => aliases)
    end
    private_class_method :activate_skill_iteration

    # Only new owner-driven revisions opt in; reads/recovery of immutable
    # predecessor payloads do not acquire a new criterion or fingerprint.
    def self.activate_profession_links(plan)
      entities = plan.fetch("entities")
      return plan unless entities.any? { |entity| entity.fetch("kind") == "profession" }

      updated = entities.map do |entity|
        if entity.fetch("kind") == "skill" && entity["profession_link_version"] != Quality::PROFESSION_LINK_VERSION
          entity.merge("profession_link_version" => Quality::PROFESSION_LINK_VERSION)
        else
          entity
        end
      end
      updated == entities ? plan : plan.merge("entities" => updated)
    end
    private_class_method :activate_profession_links

    def self.current_professions(plan, sources)
      plan.fetch("entities").select do |entity|
        entity.fetch("kind") == "profession" && entity.fetch("source_refs").any? &&
          entity.fetch("source_refs").all? { |ref| valid_source?(sources[ref.fetch("id")]) &&
            sources.fetch(ref.fetch("id")).fetch("digest") == ref.fetch("digest") }
      end
    end

    # Exact choice identities are stored with the card, not inferred during
    # extraction from a shared occupation, model prose or a custom note.
    def self.bind_profession_options(plan, card, sources)
      professions = current_professions(plan, sources).to_h { |entity| [entity.fetch("label"), entity] }
      choices = {}
      none = nil
      card.fetch("options").each do |option|
        label = option.fetch("label")
        entity = professions[label]
        if entity
          choices[option.fetch("id")] = entity.slice("id", "source_refs")
        elsif label == Quality::PROFESSION_NONE.fetch(plan.fetch("locale"))
          none = option.fetch("id")
        else
          raise Invalid, "Unknown profession choice"
        end
      end
      raise Invalid, "Profession choices require current identities" unless choices.any? && card.fetch("multiple")
      # The provider sees a bounded sample. Complete only new cards from
      # current identities, preserving validated option IDs and saved history.
      absence = Quality::PROFESSION_NONE.fetch(plan.fetch("locale"))
      raise Invalid, "Ambiguous profession choice" if professions.key?(absence)

      options = card.fetch("options").dup
      (professions.keys - options.map { |option| option.fetch("label") }).each do |label|
        id = "O-#{options.size + 1}"
        options << { "id" => id, "label" => label }
        choices[id] = professions.fetch(label).slice("id", "source_refs")
      end
      unless none
        none = "O-#{options.size + 1}"
        options << { "id" => none, "label" => absence }
      end
      card.merge("options" => options, "profession_choices" => choices, "profession_none_option_id" => none)
    end
    private_class_method :bind_profession_options

    def self.selected_profession_refs(plan, question_id:, sources:)
      card = plan.fetch("questions").find { |row| row.fetch("id") == question_id }
      answer = plan.fetch("answers")[question_id]
      raise Invalid, "Profession relation requires classified selections" unless card && answer && sources.key?(question_id) &&
        card["criterion_id"].to_s.end_with?(":profession_refs") && card["profession_choices"].is_a?(Hash)
      selected = answer.fetch("selected")
      # No positive assertion from unknown, custom, delegated, conditional,
      # explicit absence or any non-current selection.
      return [] unless sources.fetch(question_id)["disposition"] == "selected"
      return [] if selected.any? { |id| !card.fetch("profession_choices").key?(id) }

      current = current_professions(plan, sources).to_h { |entity| [entity.fetch("id"), entity] }
      selected.map do |id|
        binding = card.fetch("profession_choices").fetch(id)
        entity = current[binding.fetch("id")]
        unless entity && binding == entity.slice("id", "source_refs")
          raise Invalid, "Profession choice source changed"
        end
        entity.fetch("id")
      end.uniq.sort
    end

    def self.entity_source_ids(plan, criterion_id, sources)
      parts = criterion_id.split(":")
      return [] unless parts.size == 4

      entity = plan.fetch("entities").find { |row| row.fetch("kind") == parts[1] && row.fetch("id") == parts[2] }
      raise Invalid, "Entity source binding changed" unless entity

      refs = entity.fetch("source_refs")
      unless refs.any? && refs.all? { |ref| valid_entity_source?(sources[ref.fetch("id")], entity) &&
          sources.fetch(ref.fetch("id")).fetch("digest") == ref.fetch("digest") }
        raise Invalid, "Entity source binding changed"
      end

      refs.map { |ref| ref.fetch("id") }
    end
    private_class_method :entity_source_ids

    def self.valid_entity_source?(source, entity)
      return valid_source?(source) unless source.is_a?(Hash) && source.key?("manual_case_id")

      entity.fetch("kind") == "case" && entity.key?("owner_case_declaration") &&
        source["manual_case_id"] == entity.fetch("id") && source["kind"] == "owner_answer" &&
        source["active"] == true && Quality::SHA.match?(source["digest"].to_s)
    end
    private_class_method :valid_entity_source?

    def self.valid_source?(source)
      source.is_a?(Hash) && EvidenceReview::SOURCE_KINDS.include?(source["kind"]) &&
        source["active"] == true && source["digest"].is_a?(String) && Quality::SHA.match?(source["digest"]) &&
        !source.key?("private_case_id") && !source.key?("manual_case_id") && !Plan::UNRESOLVED.include?(source["disposition"])
    end
    private_class_method :valid_source?
  end
end
