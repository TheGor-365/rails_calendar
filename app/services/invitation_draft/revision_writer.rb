require "digest"
require "json"

module InvitationDraft
  # Internal writer only. Never accept package/evidence IDs directly from an
  # HTTP request. The future compose/refine operation supplies validated output
  # and the exact authorized context from its server-side provider request.
  class RevisionWriter
    def self.source_digest(draft)
      source = { "title" => draft.title, "goal" => draft.goal, "locale" => draft.locale,
        "questions" => draft.questions, "answers" => draft.answers }
      source["selection_seed"] = draft.selection_seed if draft.selection_seed.present?
      Digest::SHA256.hexdigest(JSON.generate(canonical(source)))
    end

    def self.canonical(value)
      case value
      when Hash then value.sort.to_h.transform_values { |item| canonical(item) }
      when Array then value.map { |item| canonical(item) }
      else value
      end
    end

    def self.persist!(draft:, revision:, context:, payload:)
      draft.with_lock do
        raise InvitationDraftSession::Conflict unless revision.is_a?(Integer) && draft.lock_version == revision
        raise InvitationDraftSession::Conflict unless draft.state == "ready"
        profile = draft.workspace.professional_profile
        unless context.is_a?(Context) && profile && context.profile.id == profile.id &&
               profile.onboarding_state == "approved" && profile.professional_capability_corrections.none? &&
               profile.approved_snapshot&.id == context.snapshot.id &&
               profile.approved_snapshot&.digest == context.snapshot.digest
          raise InvitationDraftSession::Invalid, "Stale or foreign professional context"
        end

        source = source_digest(draft)
        package = Protocol::Package.new(payload, allowed_evidence_ids: context.evidence_ids)
        documents = package.documents(locale: draft.locale)
        last = draft.invitation_draft_revisions.order(number: :desc).first
        if last && last.source_digest == source && last.context_digest == context.digest &&
           last.package_digest == package.digest && last.protocol_version == Protocol::VERSION
          return last
        end
        row = draft.invitation_draft_revisions.create!(
          professional_context_snapshot: context.snapshot,
          number: (last&.number || 0) + 1, locale: draft.locale, protocol_version: Protocol::VERSION,
          source_digest: source, context_digest: context.digest, package_digest: package.digest,
          package: package.payload, allowed_evidence_ids: context.evidence_ids,
          client_document: documents.fetch("client"), owner_document: documents.fetch("owner"),
          client_digest: Digest::SHA256.hexdigest(documents.fetch("client")),
          owner_digest: Digest::SHA256.hexdigest(documents.fetch("owner")))
        # Advance optimistic lock even though the underlying task is unchanged.
        draft.touch
        row
      end
    rescue ArgumentError, KeyError, TypeError
      raise InvitationDraftSession::Invalid, "Invalid invitation package"
    end
  end
end
