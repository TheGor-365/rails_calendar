module Activity
  # An immutable, owner-scoped index of canonical source records.
  # Legacy events keep the original type:id:kind key; repeated source changes
  # may use a positive revision for distinct, idempotent type:id:kind:vN keys.
  # Never forwards prompts/files to a model, makes charges or publishes records.
  class Recorder
    SAFE_METADATA_KEYS = %w[operation status version].freeze

    def self.record!(workspace:, subject:, kind:, title:, metadata: {}, occurred_at: Time.current, revision: nil)
      return unless workspace&.persisted? && subject&.persisted?
      return unless ActivityEvent::KINDS.include?(kind)
      return unless authorized_source?(workspace: workspace, subject: subject)
      return unless revision.nil? || (revision.is_a?(Integer) && revision.between?(1, 1_000_000))
      return unless metadata.is_a?(Hash) && (metadata.keys - SAFE_METADATA_KEYS).empty? &&
        metadata.to_json.bytesize <= 512

      key = "#{subject.class.name}:#{subject.id}:#{kind}"
      key += ":v#{revision}" if revision
      return if key.length > 180

      insert_event!(workspace: workspace, subject: subject, kind: kind, key: key,
        title: title, occurred_at: occurred_at, metadata: metadata)
    end

    # Called by the private pilot controller inside the canonical transaction.
    # No callback, recovery path, provider operation or outbox calls this method.
    # Must execute inside the transaction that performed the canonical write.
    # The caller cannot supply arbitrary title, metadata, timestamp or revision.
    def self.record_saved_task!(workspace:, draft:, action:)
      unless workspace.is_a?(Workspace) && workspace.persisted? &&
          draft.is_a?(InvitationDraftSession) && draft.persisted? &&
          draft.workspace_id == workspace.id &&
          ActivityEvent.connection.transaction_open?
        raise ArgumentError, "saved-task event requires its workspace and canonical transaction"
      end

      revision = nil
      case action
      when :created
        raise ArgumentError, "canonical creation required" unless draft.saved_change_to_id?
        kind = "invitation_draft_created"
        timestamp_column = :created_at
      when :selection_saved
        unless draft.selection_seed["version"] == "selection_v2" &&
            %w[selection_seed goal locale].any? { |name| draft.saved_changes.key?(name) } &&
            draft.saved_change_to_lock_version? && draft.lock_version.between?(1, 1_000_000)
          raise ArgumentError, "meaningful canonical selection change required"
        end
        kind = "invitation_draft_selection_saved"
        revision = draft.lock_version
        timestamp_column = :updated_at
      else
        raise ArgumentError, "unsupported saved-task action"
      end

      # Use the database-stored timestamp, not an in-memory clock value
      # that could have greater precision than the PostgreSQL column.
      at = workspace.invitation_draft_sessions.where(id: draft.id).pick(timestamp_column)
      raise ActiveRecord::RecordNotFound unless at
      key = "#{ActivityEvent::DRAFT_SUBJECT_TYPE}:#{draft.id}:#{kind}"
      key += ":v#{revision}" if revision
      metadata = revision ? { "version" => revision } : {}
      title = "##{draft.id}"
      insert_event!(workspace: workspace, subject: draft, kind: kind, key: key,
        title: title, occurred_at: at, metadata: metadata)
      event = workspace.activity_events.find_by!(event_key: key)
      unless event.kind == kind && event.subject_type == ActivityEvent::DRAFT_SUBJECT_TYPE &&
          event.subject_id == draft.id && event.title == title && event.metadata == metadata &&
          event.occurred_at == at
        raise ActiveRecord::RecordInvalid.new(event)
      end
      event
    end

    # Fixed, content-free projection from the exact canonical source.
    # May be used on creation or replay; never logs answers or digests.
    def self.record_professional_discovery!(workspace:, revision:)
      unless revision.is_a?(ProfessionalDiscoveryRevision) &&
          authorized_source?(workspace: workspace, subject: revision) &&
          revision.digest == revision.expected_digest
        raise ArgumentError, "Invalid discovery source"
      end
      at = ProfessionalDiscoveryRevision.where(id: revision.id).pick(:created_at)
      key = "ProfessionalDiscoveryRevision:#{revision.id}:profile_discovery_saved"
      title = "Professional discovery v#{revision.version}"
      metadata = { "version" => revision.version }
      insert_event!(workspace: workspace, subject: revision, kind: "profile_discovery_saved",
        key: key, title: title, occurred_at: at, metadata: metadata)
      event = workspace.activity_events.find_by!(event_key: key)
      unless event.kind == "profile_discovery_saved" && event.subject_type == "ProfessionalDiscoveryRevision" &&
          event.subject_id == revision.id && event.title == title &&
          event.metadata == metadata && event.occurred_at == at
        raise ActiveRecord::RecordInvalid.new(event)
      end
      event
    end

    def self.insert_event!(workspace:, subject:, kind:, key:, title:, occurred_at:, metadata:)
      # ON CONFLICT guarantees retries do not create duplicate notifications
      # and does not overwrite the original event/time on replay.
      ActivityEvent.insert_all(
        [{
          workspace_id: workspace.id, event_key: key, kind: kind,
          subject_type: subject.class.name, subject_id: subject.id,
          title: title.to_s.truncate(180),
          occurred_at: occurred_at, metadata: metadata,
          created_at: Time.current
        }],
        unique_by: :idx_activity_events_workspace_key
      )
    end

    private_class_method :insert_event!

    def self.authorized_source?(workspace:, subject:)
      source_workspace_id = case subject
      when ClientRequestInvitation, ProjectIntake, OwnerAiConversation
        subject.workspace_id
      when OwnerAiMessage
        subject.owner_ai_conversation&.workspace_id if subject.role == "assistant" &&
          subject.state == "settled" && subject.ai_spend_entry&.status == "settled" &&
          subject.ai_spend_entry.professional_profile&.workspace_id ==
            subject.owner_ai_conversation&.workspace_id
      when ServiceOfferingPublication
        offering = subject.service_offering
        if offering&.workspace_id == workspace.id &&
            subject.owner_user_id == workspace.owner_user_id &&
            (subject.event == "unpublish" ||
             (subject.event == "publish" && subject.service_offering_version&.approved?))
          offering.workspace_id
        end
      when ProfessionalDiscoveryRevision
        subject.professional_profile&.workspace_id if subject.author_id == workspace.owner_user_id &&
          subject.author&.role == "owner"
      when IntakeScopeRevision, IntakeRequirementSet
        subject.project_intake&.workspace_id
      when AiSpendEntry
        subject.activity_workspace&.id
      else
        return false
      end
      source_workspace_id == workspace.id
    end
    private_class_method :authorized_source?
  end
end
