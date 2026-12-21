require "digest"
require "json"

module InvitationDraft
  # Owner-only selection catalog. IDs are re-resolved on the server; a
  # category is a proposal, not a claim that a client ordered it.
  class Selection
    GROUPS = {
      "ruby" => "backend", "rails" => "backend", "postgresql" => "data",
      "html_css" => "frontend", "bootstrap" => "frontend", "javascript" => "frontend",
      "hotwire" => "frontend", "testing" => "quality", "api" => "integration",
      "tilda" => "site", "react" => "frontend", "vue" => "frontend", "python" => "data",
      "nextjs" => "frontend", "cms" => "site", "shopify" => "site",
      "ai_agents" => "automation", "automation" => "automation", "mobile" => "frontend"
    }.freeze
    OPERATIONS = {
      "backend" => %w[repair forms features integration tests audit],
      "data" => %w[repair data_import data_report automation audit],
      "frontend" => %w[repair interface forms responsive features tests],
      "quality" => %w[tests repair audit],
      "integration" => %w[integration repair automation tests audit],
      "site" => %w[new_site interface responsive forms content repair],
      "automation" => %w[automation integration features audit tests]
    }.freeze
    # One optional main area per selected operation; a proposal, not a
    # diagnosis or a commitment. Keep IDs stable for saved drafts.
    ACTION_FOCUS = {
      "repair" => %w[behavior errors performance],
      "forms" => %w[validation persistence workflow],
      "features" => %w[business_logic user_flow admin],
      "integration" => %w[api webhooks external_service],
      "tests" => %w[unit integration system],
      "audit" => %w[code performance dependencies],
      "data_import" => %w[mapping cleaning import],
      "data_report" => %w[aggregation visualization export],
      "automation" => %w[workflow scheduled_jobs notifications],
      "interface" => %w[layout components navigation],
      "responsive" => %w[mobile tablet cross_viewport],
      "new_site" => %w[landing business catalog],
      "content" => %w[copy media structure]
    }.transform_values(&:freeze).freeze

    def self.focus_options(operation)
      ACTION_FOCUS.fetch(operation) + ["unknown"]
    end

    def self.focus_label(operation, id, locale:)
      key = id == "unknown" ? "scopes.unknown" : "focus_options.#{operation}.#{id}"
      I18n.t("invitation_selection.#{key}", locale: locale, raise: true)
    end

    GROUP_ICONS = {
      "backend" => "code-slash", "frontend" => "window", "data" => "database",
      "quality" => "clipboard-check", "integration" => "diagram-3",
      "site" => "globe", "automation" => "gear", "services" => "briefcase"
    }.freeze
    MAX_CATEGORIES = 6
    SCOPES = %w[single several project unknown].freeze
    SITUATIONS = %w[existing new review unknown].freeze

    def initialize(owner:, workspace:)
      @context = Context.new(owner: owner, workspace: workspace, allow_private_classifications: true)
      @sources = @context.payload.fetch("capabilities").filter_map do |row|
        domain = row.fetch("domain")
        next unless GROUPS.key?(domain) && row["delivery_mode"] != "excluded" && row["willingness"] != "not_interested"
        row.slice("id", "domain", "delivery_mode", "experience_claim", "evidence_status", "willingness")
          .merge("group" => GROUPS.fetch(domain))
      end
      eligible = @sources.index_by { |row| row.fetch("id") }
      workspace.service_offerings.where.not(published_version_id: nil).includes(:published_version).order(:position, :id).limit(30).each do |offering|
        version = offering.published_version
        next unless version&.approved? && version.service_offering_id == offering.id &&
          version.professional_context_snapshot_id == @context.snapshot.id
        capability = eligible["CAP-#{version.professional_capability_id}"]
        next unless capability
        @sources << capability.merge("id" => "SVC-#{version.id}", "capability_id" => capability.fetch("id"),
          "service_title" => version.title, "service_digest" => version.digest,
          "service_summary" => version.summary, "service_scope" => version.included_scope,
          "service_delivery_mode" => version.delivery_mode)
      end
      @digest = Digest::SHA256.hexdigest(JSON.generate([@context.snapshot.digest, @sources]))
    end

    def catalog(locale:)
      { digest: @digest, categories: @sources.map { |source|
        { id: source.fetch("id"), label: category_label(source, locale),
          group: source["service_title"] ? "services" : source.fetch("group"),
          icon: GROUP_ICONS.fetch(source.fetch("group")),
          mode: label("modes.#{source.fetch('delivery_mode')}", locale),
          operations: OPERATIONS.fetch(source.fetch("group")).map { |id|
            { id: id, label: label("operations.#{id}", locale),
              focus_options: self.class.focus_options(id).map { |focus| { id: focus, label: self.class.focus_label(id, focus, locale: locale) } } }
          } }
      }, groups: GROUP_ICONS.map { |id, icon| { id: id, icon: icon, label: label("groups.#{id}", locale) } },
        focus_label: label("focus_label", locale), max_categories: MAX_CATEGORIES, scopes: SCOPES.map { |id| { id: id, label: label("scopes.#{id}", locale) } },
        situations: SITUATIONS.map { |id| { id: id, label: label("situations.#{id}", locale) } } }
    end

    def attributes!(input, locale:)
      return multi_attributes!(input, locale: locale) if input.is_a?(Hash) && input.key?("items")
      raise InvitationDraftSession::Invalid unless input.is_a?(Hash) &&
        input.keys.sort == %w[catalog_digest category_id notes operations scope situation title] &&
        input["catalog_digest"] == @digest && Protocol::LABELS.key?(locale)
      source = @sources.find { |row| row["id"] == input["category_id"] }
      operations, scope, situation, notes, title = input.values_at("operations", "scope", "situation", "notes", "title")
      unless source && operations.is_a?(Array) && operations.size.between?(1, 6) &&
        operations.all? { |id| id.is_a?(String) && OPERATIONS.fetch(source.fetch("group")).include?(id) } &&
        operations.uniq == operations && SCOPES.include?(scope) && SITUATIONS.include?(situation) &&
        notes.is_a?(String) && notes.length <= 800 && title.is_a?(String) && title.length <= 120 &&
        (title.strip.empty? || title.strip.length >= 5)
        raise InvitationDraftSession::Invalid, "Invalid selection"
      end
      names = operations.map { |id| label("operations.#{id}", locale) }
      category = category_label(source, locale)
      generated = "#{category} — #{names.join(', ')}".truncate(120, omission: "…")
      seed = { "version" => "selection_v1", "catalog_digest" => @digest,
        "source" => source, "operations" => operations, "scope" => scope,
        "situation" => situation, "notes" => notes.strip,
        "status" => "owner_proposed_not_client_confirmed" }
      goal = [category, names.join("; "), label("scopes.#{scope}", locale),
        label("situations.#{situation}", locale), notes.strip].reject(&:blank?).join(" · ")
      { title: title.strip.presence || generated, goal: goal, locale: locale, selection_seed: seed }
    end

    # Recovery accepts incomplete controls, never invents selected facts and
    # never generates a canonical title/goal. Revalidate against the live catalog.
    def checkpoint_payload!(input, locale:)
      invalid = InvitationDraftSession::Invalid
      unless input.is_a?(Hash) && input.keys.sort == %w[catalog_digest items notes] &&
             input["catalog_digest"] == @digest && Protocol::LABELS.key?(locale) &&
             input["notes"].is_a?(String) && input["notes"].length <= 800 &&
             input["items"].is_a?(Array) && input["items"].size <= MAX_CATEGORIES
        raise invalid
      end
      items = input.fetch("items").map do |item|
        unless item.is_a?(Hash) && [%w[category_id operations scopes situation],
          %w[action_details category_id operations scopes situation]].include?(item.keys.sort)
          raise invalid
        end
        source = @sources.find { |row| row["id"] == item["category_id"] }
        operations, scopes, situation = item.values_at("operations", "scopes", "situation")
        unless source && operations.is_a?(Array) && operations.size <= 6 &&
               operations.uniq == operations && (operations - OPERATIONS.fetch(source.fetch("group"))).empty? &&
               scopes.is_a?(Array) && scopes.size <= SCOPES.size && scopes.uniq == scopes &&
               (scopes - SCOPES).empty? && (!scopes.include?("unknown") || scopes.size == 1) &&
               (situation.nil? || SITUATIONS.include?(situation))
          raise invalid
        end
        normalized = { "category_id" => source.fetch("id"), "operations" => operations.sort,
          "scopes" => scopes.sort, "situation" => situation }
        if item.key?("action_details")
          details = normalize_action_details!(item.fetch("action_details"), operations)
          normalized["action_details"] = details if details.any?
        end
        normalized
      end
      ids = items.map { |item| item.fetch("category_id") }
      raise invalid unless ids.uniq == ids
      payload = { "catalog_digest" => @digest, "items" => items.sort_by { |item| item.fetch("category_id") },
        "notes" => input.fetch("notes") }
      raise invalid if JSON.generate(payload).bytesize > 12000
      payload
    end

    # V2 binds all facets to a specific category. V1 remains readable and
    # supported for already saved drafts and existing private API consumers.
    def multi_attributes!(input, locale:)
      unless input.keys.sort == %w[catalog_digest items notes] &&
             input["catalog_digest"] == @digest && Protocol::LABELS.key?(locale) &&
             input["notes"].is_a?(String) && input["notes"].length <= 800 &&
             input["items"].is_a?(Array) && input["items"].size.between?(1, MAX_CATEGORIES)
        raise InvitationDraftSession::Invalid, "Invalid selection"
      end

      items = input.fetch("items").map do |item|
        unless item.is_a?(Hash) && [%w[category_id operations scopes situation],
          %w[action_details category_id operations scopes situation]].include?(item.keys.sort)
          raise InvitationDraftSession::Invalid, "Invalid selection item"
        end
        source = @sources.find { |row| row["id"] == item["category_id"] }
        operations, scopes, situation = item.values_at("operations", "scopes", "situation")
        unless source && operations.is_a?(Array) && operations.size.between?(1, 6) &&
               operations.uniq == operations && (operations - OPERATIONS.fetch(source.fetch("group"))).empty? &&
               scopes.is_a?(Array) && scopes.any? && scopes.uniq == scopes &&
               (scopes - SCOPES).empty? && (!scopes.include?("unknown") || scopes.size == 1) &&
               SITUATIONS.include?(situation)
          raise InvitationDraftSession::Invalid, "Invalid selection facets"
        end
        normalized = { "source" => source, "operations" => operations.sort, "scopes" => scopes.sort, "situation" => situation }
        if item.key?("action_details")
          details = normalize_action_details!(item.fetch("action_details"), operations)
          normalized["action_details"] = details if details.any?
        end
        normalized
      end
      ids = items.map { |item| item.fetch("source").fetch("id") }
      raise InvitationDraftSession::Invalid, "Duplicate category" unless ids.uniq == ids
      items.sort_by! { |item| item.fetch("source").fetch("id") }

      seed = { "version" => "selection_v2", "catalog_digest" => @digest,
        "items" => items, "notes" => input.fetch("notes").strip,
        "status" => "owner_proposed_not_client_confirmed" }
      raise InvitationDraftSession::Invalid, "Selection too large" if JSON.generate(seed).bytesize > 12_000

      details = items.map do |item|
        [category_label(item.fetch("source"), locale),
         item.fetch("operations").map { |id| label("operations.#{id}", locale) }.join(", "),
         item.fetch("scopes").map { |id| label("scopes.#{id}", locale) }.join(", "),
         label("situations.#{item.fetch('situation')}", locale)].join(" · ")
      end
      title = self.class.short_title(seed, locale: locale)
      goal = (details + [seed.fetch("notes")]).reject(&:blank?).join("\n")
      # The structured seed is authoritative; never truncate or drop a facet.
      raise InvitationDraftSession::Invalid, "Selection summary too large" if goal.length > 3000
      { title: title, goal: goal, locale: locale, selection_seed: seed }
    end

    # Deterministic, localized, two/three-word description of the proposed work.
    # Never include technology lists or ask a paid provider to name a draft.
    # Also usable for displaying older v2 drafts without changing stored titles.
    def self.short_title(seed, locale:)
      return unless seed.is_a?(Hash) && seed["version"] == "selection_v2"
      items = seed["items"]
      return unless items.is_a?(Array) && items.any? && items.all? { |item| item.is_a?(Hash) && item["operations"].is_a?(Array) && item["source"].is_a?(Hash) }

      operations = items.flat_map { |item| item["operations"] }.uniq
      return if operations.empty? || (operations - OPERATIONS.values.flatten).any?

      key = if operations.one?
        operations.first
      elsif items.all? { |item| item["situation"] == "new" }
        "development"
      elsif items.any? { |item| %w[backend frontend site].include?(item["source"]["group"]) }
        "web_improvements"
      else
        "improvements"
      end
      I18n.t("invitation_workspace.short_titles.#{key}", locale: locale, raise: true)
    end

    # Human-readable owner label only; the canonical short_title, stored
    # title, seed, identity and event ledger remain unchanged. Use the saved
    # operation types and unambiguous explicit focus, never private notes.
    def self.display_title(seed, locale:)
      return unless short_title(seed, locale: locale)
      items = seed.fetch("items")
      operations = items.flat_map { |item| item.fetch("operations") }.uniq.sort
      labels = operations.first(3).map do |operation|
        label = I18n.t("invitation_workspace.short_titles.#{operation}", locale: locale, raise: true)
        focus = shared_display_focus(items, operation)
        label = "#{label} (#{focus_label(operation, focus, locale: locale)})" if focus
        label
      end
      labels << "+#{operations.size - 3}" if operations.size > 3
      labels.join(" · ")
    end

    # Only a unanimous, explicit known focus across every selected category
    # for this operation is a fact we can put in its shared display label.
    def self.shared_display_focus(items, operation)
      matching = items.select { |item| item.fetch("operations").include?(operation) }
      focuses = matching.map do |item|
        details = item["action_details"]
        next nil unless details.is_a?(Hash)
        detail = details[operation]
        next nil unless detail.is_a?(Hash)
        detail["focus"]
      end
      focus = focuses.first
      focus if ACTION_FOCUS.fetch(operation).include?(focus) && focuses.all? { |value| value == focus }
    end
    private_class_method :shared_display_focus

    # Private display projection uses only saved facts, including if the
    # current approved catalog has changed. No source re-resolution or writes.
    def self.action_detail_projection(seed, locale:)
      return [] unless seed.is_a?(Hash) && seed["version"] == "selection_v2" && seed["items"].is_a?(Array)
      seed["items"].filter_map do |item|
        next unless item.is_a?(Hash) && item["source"].is_a?(Hash) && item["operations"].is_a?(Array) && item["action_details"].is_a?(Hash)
        source = item["source"]
        allowed = OPERATIONS.fetch(source["group"], [])
        rows = item["operations"].filter_map do |operation|
          detail = item["action_details"][operation]
          next unless allowed.include?(operation) && detail.is_a?(Hash)
          scope = detail["scope"]
          situation = detail["situation"]
          focus = detail["focus"]
          valid_focus = focus_options(operation).include?(focus)
          next unless SCOPES.include?(scope) || SITUATIONS.include?(situation) || valid_focus
          row = { operation: I18n.t("invitation_selection.operations.#{operation}", locale: locale, raise: true),
            scope: SCOPES.include?(scope) ? I18n.t("invitation_selection.scopes.#{scope}", locale: locale, raise: true) : nil,
            situation: SITUATIONS.include?(situation) ? I18n.t("invitation_selection.situations.#{situation}", locale: locale, raise: true) : nil }
          row[:focus] = focus_label(operation, focus, locale: locale) if valid_focus
          row
        end
        next if rows.empty?
        domain = source["domain"]
        section = OwnerIntelligence::Catalog.options_for("B").key?(domain) ? "B" : "C"
        category = source["service_title"].presence ||
          I18n.t("owner_setup.options.#{section}.#{domain}", locale: locale,
            default: OwnerIntelligence::Catalog.options_for(section).fetch(domain, domain.to_s))
        { category: category, icon: GROUP_ICONS.fetch(source["group"], "briefcase"), actions: rows }
      end
    end

    def self.verify_current!(owner:, draft:)
      return if draft.selection_seed.blank?
      selection = new(owner: owner, workspace: draft.workspace)
      unless selection.catalog(locale: draft.locale).fetch(:digest) == draft.selection_seed["catalog_digest"]
        raise Context::Unavailable, "Selection catalog changed; review a new draft"
      end
    end

    private

    # Optional independent facts about a selected action. Category-level
    # facets are not defaults for individual actions; missing means unallocated.
    # Keep the v2 envelope and omit empty details to preserve existing replay.
    def normalize_action_details!(input, operations)
      unless input.is_a?(Hash) && (input.keys - operations).empty?
        raise InvitationDraftSession::Invalid, "Invalid action details"
      end

      input.sort.to_h.each_with_object({}) do |(operation, detail), normalized|
        unless detail.is_a?(Hash) && detail.any? &&
          (detail.keys - %w[scope situation focus]).empty? &&
          (!detail.key?("scope") || SCOPES.include?(detail["scope"])) &&
          (!detail.key?("situation") || SITUATIONS.include?(detail["situation"])) &&
          (!detail.key?("focus") || self.class.focus_options(operation).include?(detail["focus"]))
          raise InvitationDraftSession::Invalid, "Invalid action detail facets"
        end
        normalized[operation] = detail.sort.to_h
      end
    end

    def label(key, locale)
      I18n.t("invitation_selection.#{key}", locale: locale, raise: true)
    end

    def category_label(source, locale)
      return source["service_title"] if source["service_title"]
      domain = source.fetch("domain")
      section = OwnerIntelligence::Catalog.options_for("B").key?(domain) ? "B" : "C"
      I18n.t("owner_setup.options.#{section}.#{domain}", locale: locale,
        default: OwnerIntelligence::Catalog.options_for(section).fetch(domain))
    end
  end
end
