module InvitationDraft
  # Owner-only preflight for a future explicit addressed delivery. This is not
  # a privacy classifier, approval, delivery receipt, or permission to send.
  # Revalidate every guard under the actual delivery transaction in AI4.2.
  class DeliveryPreview
    def self.call(owner:, draft:)
      unless owner&.role == "owner" && draft.workspace.owner_user_id == owner.id
        raise InvitationDraftSession::Invalid, "Owner draft required"
      end

      draft.reload
      raise InvitationDraftSession::Conflict unless draft.state == "ready" &&
        !draft.ai_operation_pending? && !draft.selection_checkpoint.present?

      row = draft.invitation_draft_revisions.order(number: :desc).first
      raise InvitationDraftSession::Conflict unless row

      Selection.verify_current!(owner: owner, draft: draft)
      context = Context.new(owner: owner, workspace: draft.workspace.reload,
        allow_private_classifications: true)
      unless row.source_digest == RevisionWriter.source_digest(draft) &&
             row.context_digest == context.digest &&
             row.professional_context_snapshot_id == context.snapshot.id &&
             row.locale == draft.locale && row.protocol_version == Protocol::VERSION
        raise InvitationDraftSession::Conflict
      end

      package = Protocol::Package.new(row.package, allowed_evidence_ids: context.evidence_ids)
      documents = package.documents(locale: row.locale)
      client = row.document_for("client")
      unless package.digest == row.package_digest &&
             documents.fetch("client") == client &&
             documents.fetch("owner") == row.document_for("owner")
        raise InvitationDraftSession::Invalid, "Invalid document pair"
      end

      # Do not return the owner document, source/context, evidence or recipient
      # directory. Exact client bytes still require human review and consent.
      { draft_id: draft.id, draft_revision: draft.lock_version,
        document_number: row.number, package_digest: row.package_digest,
        client_digest: row.client_digest, locale: row.locale,
        client_document: client, approval_required: true }
    rescue Context::Unavailable
      raise InvitationDraftSession::Conflict
    rescue InvitationDraftRevision::IntegrityError, ArgumentError, KeyError, TypeError
      raise InvitationDraftSession::Invalid, "Invalid delivery preview"
    end
  end
end
