module DomainOutbox
  # Explicit, bounded replay. Never contacts a provider, sends client emails,
  # changes canonical records, or executes arbitrary source_type constants.
  # The default remains the explicit manual replay. The scheduled J2 worker
  # may select only the reviewed professional-discovery family.
  class Replayer
    class SourceUnavailable < StandardError; end

    def self.run!(workspace:, limit: 25, now: Time.current, family: :all)
      raise ArgumentError, "persisted workspace required" unless workspace.is_a?(Workspace) && workspace.persisted?
      raise ArgumentError, "limit must be 1..100" unless limit.is_a?(Integer) && limit.between?(1, 100)

      raise ArgumentError, "unsupported replay family" unless %i[all professional_discovery].include?(family)

      scope = DomainOutboxEvent.where(workspace_id: workspace.id)
      if family == :professional_discovery
        scope = scope.where(source_type: "ProfessionalDiscoveryRevision", kind: "profile_discovery_saved")
      end
      summary = { attempted: 0, delivered: 0, failed: 0 }
      ids = scope.due(now).limit(limit).pluck(:id)

      ids.each do |id|
        event = scope.find_by(id: id)
        next unless event

        attempts_before = nil
        begin
          event.with_lock do
            next unless in_family?(event, workspace: workspace, family: family) &&
              event.state.in?(%w[pending failed]) &&
              event.attempts < DomainOutboxEvent::MAX_ATTEMPTS &&
              (event.next_attempt_at.nil? || event.next_attempt_at <= now)

            attempts_before = event.attempts
            summary[:attempted] += 1
            deliver!(event, workspace: workspace)
            event.update!(
              state: "delivered", attempts: attempts_before + 1,
              next_attempt_at: nil, last_error_code: nil, delivered_at: now
            )
            summary[:delivered] += 1
          end
        rescue StandardError => error
          # Delivery ran inside the row transaction, so its projection was
          # rolled back on failure. Recheck the row under lock: another worker
          # may have completed/failed it between the rollback and this update.
          # Never account for a second attempt on that worker's behalf.
          event.with_lock do
            next unless in_family?(event, workspace: workspace, family: family) && attempts_before &&
              event.attempts == attempts_before &&
              event.state.in?(%w[pending failed])

            attempts = attempts_before + 1
            event.update!(
              state: "failed", attempts: attempts,
              last_error_code: error.class.name.truncate(80),
              # A terminal failure is not due at a fictional future time.
              next_attempt_at: attempts < DomainOutboxEvent::MAX_ATTEMPTS ?
                now + [2**attempts, 3600].min.seconds : nil
            )
            summary[:failed] += 1
          end
        end
      end

      summary
    end

    def self.in_family?(event, workspace:, family:)
      event.workspace_id == workspace.id && (family == :all ||
        (event.source_type == "ProfessionalDiscoveryRevision" && event.kind == "profile_discovery_saved"))
    end
    private_class_method :in_family?

    def self.deliver!(event, workspace:)
      case [event.source_type, event.kind]
      when ["ProjectIntake", "intake_created"]
        source = ProjectIntake.where(workspace_id: workspace.id).find_by(id: event.source_id)
        raise SourceUnavailable, "intake not in workspace or changed" unless source &&
          event.source_version == 1 && source.created_at.to_i == event.occurred_at.to_i

        Activity::Recorder.record!(
          workspace: workspace, subject: source, kind: "intake_created",
          title: source.title, occurred_at: event.occurred_at
        )
      when ["ProfessionalDiscoveryRevision", "profile_discovery_saved"]
        source = ProfessionalDiscoveryRevision.joins(:professional_profile)
          .where(professional_profiles: { workspace_id: workspace.id })
          .find_by(id: event.source_id, version: event.source_version, author_id: workspace.owner_user_id)
        raise SourceUnavailable, "discovery source unavailable" unless source &&
          source.author.role == "owner" && source.digest == source.expected_digest &&
          source.created_at == event.occurred_at
        Activity::Recorder.record_professional_discovery!(workspace: workspace, revision: source)
      when ["IntakeScopeRevision", "scope_revision_saved"]
        source = IntakeScopeRevision.joins(:project_intake)
          .where(project_intakes: { workspace_id: workspace.id })
          .find_by(id: event.source_id, version: event.source_version)
        raise SourceUnavailable, "scope snapshot not in workspace or changed" unless source &&
          source.created_at.to_i == event.occurred_at.to_i &&
          source.author_role.in?(%w[client owner])

        Activity::Recorder.record!(
          workspace: workspace, subject: source, kind: "scope_revision_saved",
          title: "#{source.author_role == 'client' ? 'Client' : 'Owner'} scope revision v#{source.version}",
          metadata: { "version" => source.version }, occurred_at: event.occurred_at
        )
      when ["IntakeRequirementSet", "requirements_saved"]
        source = IntakeRequirementSet.joins(:project_intake)
          .where(project_intakes: { workspace_id: workspace.id })
          .find_by(id: event.source_id, version: event.source_version)
        raise SourceUnavailable, "source not in workspace" unless source
        if source.contextual? && !source.contextual_source_current?
          raise SourceUnavailable, "contextual source no longer matches submitted receipt"
        end

        Activity::Recorder.record!(
          workspace: workspace, subject: source, kind: "requirements_saved",
          title: "#{source.project_intake.title} · v#{source.version}",
          metadata: { "version" => source.version }, occurred_at: event.occurred_at
        )
      when ["ClientRequestInvitation", "invitation_issued"],
           ["ClientRequestInvitation", "invitation_claimed"],
           ["ClientRequestInvitation", "invitation_submitted"],
           ["ClientRequestInvitation", "invitation_revoked"]
        source = ClientRequestInvitation.where(workspace_id: workspace.id)
          .find_by(id: event.source_id)
        version_field = DomainOutboxEvent::INVITATION_EVENT_FIELDS[event.kind]
        raise SourceUnavailable, "source not in workspace" unless source && version_field &&
          version_field.first == event.source_version &&
          source.public_send(version_field.last).present? &&
          source.public_send(version_field.last).to_i == event.occurred_at.to_i

        Activity::Recorder.record!(
          workspace: workspace, subject: source, kind: event.kind,
          title: source.seed_title, occurred_at: event.occurred_at
        )
      when ["ServiceOfferingPublication", "service_published"],
           ["ServiceOfferingPublication", "service_unpublished"]
        source = ServiceOfferingPublication.joins(:service_offering)
          .where(service_offerings: { workspace_id: workspace.id })
          .find_by(id: event.source_id)
        expected_kind = source&.event == "publish" ? "service_published" : "service_unpublished"
        raise SourceUnavailable, "publication does not match owner or revision" unless
          source && event.kind == expected_kind && event.source_version == 1 &&
          source.owner_user_id == workspace.owner_user_id &&
          (source.event == "unpublish" ||
           (source.service_offering_version&.approved? &&
            source.service_offering_version.service_offering_id == source.service_offering_id))

        title = source.event == "publish" ? source.service_offering_version.title :
          "Service #{source.service_offering.key} unpublished"
        Activity::Recorder.record!(
          workspace: workspace, subject: source, kind: event.kind,
          title: title, occurred_at: event.occurred_at
        )
      when ["OwnerAiMessage", "ai_reply_saved"]
        source = OwnerAiMessage.joins(:owner_ai_conversation)
          .where(owner_ai_conversations: { workspace_id: workspace.id })
          .find_by(id: event.source_id, sequence: event.source_version,
                   role: "assistant", state: "settled")
        raise SourceUnavailable, "source not in workspace" unless source &&
          source.ai_spend_entry&.status == "settled" &&
          source.ai_spend_entry.professional_profile&.workspace_id == workspace.id

        Activity::Recorder.record!(
          workspace: workspace, subject: source, kind: "ai_reply_saved",
          title: "AI reply saved", occurred_at: event.occurred_at
        )
      else
        raise SourceUnavailable, "unsupported source"
      end

      # Recorder deliberately returns nil for invalid/foreign subjects; verify
      # that the expected immutable event actually exists before acking.
      key = "#{event.source_type}:#{event.source_id}:#{event.kind}"
      raise SourceUnavailable, "event not projected" unless ActivityEvent.exists?(
        workspace_id: workspace.id, event_key: key
      )
    end
    private_class_method :deliver!
  end
end
