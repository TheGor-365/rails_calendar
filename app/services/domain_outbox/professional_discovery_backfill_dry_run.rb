module DomainOutbox
  # Read-only, owner-scoped reconciliation of discovery revision metadata.
  # This is not a payload integrity audit, a repair command or a queue health check.
  class ProfessionalDiscoveryBackfillDryRun
    SOURCE_TYPE = "ProfessionalDiscoveryRevision"
    SOURCE_KIND = "profile_discovery_saved"
    MAX_PAGE_SIZE = 25
    MAX_SCAN = 250
    CURSOR_TTL = 15.minutes
    CURSOR_PURPOSE = "rc:outbox:backfill-dry-run:professional-discovery:v1"
    CURSOR_SALT = "rc:outbox:professional-discovery-dry-run:cursor:v1"

    def self.preview(owner:, limit: MAX_PAGE_SIZE, cursor: nil)
      workspace = OperatorAccess.workspace_for!(owner: owner)
      unless User.exists?(id: owner.id, role: "owner") &&
          Workspace.exists?(id: workspace.id, owner_user_id: owner.id)
        raise ArgumentError, "verified owner workspace required"
      end
      unless limit.is_a?(Integer) && limit.between?(1, MAX_PAGE_SIZE)
        raise ArgumentError, "discovery dry-run limit must be an integer 1..25"
      end

      scope = ProfessionalDiscoveryRevision.joins(:professional_profile)
        .where(professional_profiles: { workspace_id: workspace.id })
      state = if cursor.nil?
        {
          "ceiling_id" => scope.maximum(:id) || 0, "after_id" => 0,
          "scanned" => 0, "expires_at" => (Time.current + CURSOR_TTL).to_i
        }
      else
        read_cursor!(cursor, owner: owner, workspace: workspace)
      end

      page_size = [limit, MAX_SCAN - state.fetch("scanned")].min
      rows = scope.where("professional_discovery_revisions.id > ? AND professional_discovery_revisions.id <= ?",
        state.fetch("after_id"), state.fetch("ceiling_id"))
        .order("professional_discovery_revisions.id ASC").limit(page_size + 1)
        .pluck("professional_discovery_revisions.id", "professional_discovery_revisions.version",
          "professional_discovery_revisions.author_id", "professional_discovery_revisions.created_at")
      has_more = rows.size > page_size
      rows = rows.first(page_size)

      counts = {
        already_indexed: 0, projection_only: 0, envelope_only: 0,
        missing_both: 0, inconsistent_records: 0, ineligible_sources: 0
      }
      rows.each do |id, version, author_id, created_at|
        category = if author_id == owner.id && version.is_a?(Integer) && version.positive? && created_at
          classify(workspace: workspace, id: id, version: version, created_at: created_at)
        else
          :ineligible_sources
        end
        counts[category] += 1
      end

      scanned = state.fetch("scanned") + rows.size
      budget_exhausted = has_more && scanned >= MAX_SCAN
      next_cursor = if has_more && !budget_exhausted
        issue_cursor(owner: owner, workspace: workspace, state: state.merge(
          "after_id" => rows.last.first, "scanned" => scanned))
      end

      {
        source_type: SOURCE_TYPE, inspected: rows.size, **counts,
        payload_integrity_checked: false, has_more: has_more,
        scan_budget_exhausted: budget_exhausted, next_cursor: next_cursor
      }
    end

    # Limit reads even when corrupt artifacts duplicate an immutable source.
    # Compare fixed title and exact JSONB metadata in SQL; never select their
    # contents, source payload, digest, private answers or provider data.
    def self.classify(workspace:, id:, version:, created_at:)
      envelopes = DomainOutboxEvent.where(workspace_id: workspace.id,
        source_type: SOURCE_TYPE, source_id: id).limit(2)
        .pluck(:kind, :source_version, :occurred_at)
      envelope = envelopes == [[SOURCE_KIND, version, created_at]]

      key = "#{SOURCE_TYPE}:#{id}:#{SOURCE_KIND}"
      activity_scope = ActivityEvent.where(workspace_id: workspace.id)
      exact_content = ActivityEvent.sanitize_sql_array([
        "CASE WHEN title = ? AND metadata = CAST(? AS jsonb) THEN 1 ELSE 0 END",
        "Professional discovery v#{version}", { "version" => version }.to_json
      ])
      projections = activity_scope.where(event_key: key).or(
        activity_scope.where(subject_type: SOURCE_TYPE, subject_id: id)
      ).limit(2).pluck(:event_key, :subject_type, :subject_id, :kind, :occurred_at, Arel.sql(exact_content))
      activity = projections == [[key, SOURCE_TYPE, id, SOURCE_KIND, created_at, 1]]

      if (envelopes.any? && !envelope) || (projections.any? && !activity)
        :inconsistent_records
      elsif envelope
        activity ? :already_indexed : :envelope_only
      else
        activity ? :projection_only : :missing_both
      end
    end
    private_class_method :classify

    def self.issue_cursor(owner:, workspace:, state:)
      encryptor.encrypt_and_sign(
        state.merge("owner_user_id" => owner.id, "workspace_id" => workspace.id,
          "source_type" => SOURCE_TYPE),
        purpose: CURSOR_PURPOSE, expires_at: Time.at(state.fetch("expires_at"))
      )
    end
    private_class_method :issue_cursor

    def self.read_cursor!(cursor, owner:, workspace:)
      unless cursor.is_a?(String) && cursor.bytesize.between?(1, 2048)
        raise ArgumentError, "invalid discovery dry-run cursor"
      end

      state = encryptor.decrypt_and_verify(cursor, purpose: CURSOR_PURPOSE)
      valid = state.is_a?(Hash) &&
        state.keys.sort == %w[after_id ceiling_id expires_at owner_user_id scanned source_type workspace_id] &&
        state["owner_user_id"] == owner.id &&
        state["workspace_id"] == workspace.id &&
        state["source_type"] == SOURCE_TYPE &&
        %w[ceiling_id after_id scanned expires_at].all? { |key| state[key].is_a?(Integer) } &&
        state["ceiling_id"].positive? &&
        state["after_id"].between?(1, state["ceiling_id"]) &&
        state["scanned"].between?(1, MAX_SCAN - 1) &&
        state["expires_at"] > Time.current.to_i
      raise ArgumentError, "invalid discovery dry-run cursor" unless valid

      state
    rescue ActiveSupport::MessageEncryptor::InvalidMessage
      raise ArgumentError, "invalid discovery dry-run cursor"
    end
    private_class_method :read_cursor!

    def self.encryptor
      @encryptor ||= ActiveSupport::MessageEncryptor.new(
        Rails.application.key_generator.generate_key(
          CURSOR_SALT, ActiveSupport::MessageEncryptor.key_len("aes-256-gcm")
        ),
        cipher: "aes-256-gcm"
      )
    end
    private_class_method :encryptor
  end
end
