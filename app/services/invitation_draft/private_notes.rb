module InvitationDraft
  # Isolated private notes. No mutation of package, delivery token, draft
  # answers, AI context, billing, or receipt; all writes append an exact
  # document-bound author revision under the same parent lock as delivery.
  class PrivateNotes
    MAX_NOTE = 200

    def initialize(owner:, draft:)
      @owner = owner
      @draft = draft
    end

    def read(number:)
      with_document(number) { |row, editable| projection(row, editable) }
    end

    def save!(number:, package_digest:, requirement_id:, base_version:, note:)
      unless package_digest.is_a?(String) && package_digest.match?(/\A[0-9a-f]{64}\z/) &&
             requirement_id.is_a?(String) && requirement_id.length <= 40 && requirement_id.match?(/\AR-[0-9]+\z/) &&
             base_version.is_a?(Integer) && base_version.between?(0, 2_147_483_646) &&
             note.is_a?(String) && note.length <= MAX_NOTE && !note.include?("\u0000")
        raise InvitationDraftSession::Invalid
      end

      with_document(number) do |row, editable|
        raise InvitationDraftSession::Conflict unless editable && row.package_digest == package_digest
        raise InvitationDraftSession::Invalid unless row.package.fetch("blocks").any? { |block| block.fetch("id") == requirement_id }
        scope = notes(row).where(requirement_id: requirement_id)
        current = scope.order(version: :desc).first
        version = current&.version || 0
        raise InvitationDraftSession::Conflict unless version == base_version
        normalized = note.strip
        unless normalized == (current&.note || "")
          scope.create!(version: version + 1, note: normalized)
        end
        projection(row, editable)
      end
    rescue ActiveRecord::RecordNotUnique
      raise InvitationDraftSession::Conflict
    end

    private

    def with_document(number)
      unless (Rails.env.development? || Rails.env.test?) && ENV["RC_LOCAL_CLIENT_REQUESTS_ENABLED"] == "true" &&
             @owner&.id && number.is_a?(Integer) && number.positive?
        raise InvitationDraftSession::Invalid
      end
      workspace = @draft.workspace
      workspace.with_lock do
        @draft.with_lock do
          unless @owner.reload.role == "owner" && workspace.owner_user_id == @owner.id && @draft.workspace_id == workspace.id
            raise InvitationDraftSession::Invalid
          end
          row = @draft.invitation_draft_revisions.find_by(number: number)
          raise ActiveRecord::RecordNotFound unless row
          canonical = Protocol::Package.new(row.package, allowed_evidence_ids: row.allowed_evidence_ids)
          unless canonical.digest == row.package_digest &&
                 canonical.documents(locale: row.locale) == { "owner" => row.document_for("owner"), "client" => row.document_for("client") }
            raise InvitationDraftSession::Conflict
          end
          editable = @draft.state == "ready" && !@draft.ai_operation_pending? &&
            @draft.invitation_draft_revisions.maximum(:number) == row.number &&
            !workspace.client_request_invitations.exists?(invitation_draft_revision_id: row.id)
          yield row, editable
        end
      end
    rescue InvitationDraftRevision::IntegrityError, ArgumentError, KeyError, TypeError
      raise InvitationDraftSession::Conflict
    end

    def notes(row)
      InvitationDraftNoteRevision.where(invitation_draft_revision_id: row.id, author_id: @owner.id)
    end

    def projection(row, editable)
      # PostgreSQL DISTINCT ON returns only the latest revision per card;
      # history remains intact and never enters any other projection.
      latest = notes(row).select("DISTINCT ON (requirement_id) invitation_draft_note_revisions.*")
        .order(:requirement_id, version: :desc)
      { document_number: row.number, package_digest: row.package_digest, editable: editable,
        notes: latest.index_by(&:requirement_id).transform_values { |note|
          { note: note.note, version: note.version, updated_at: note.created_at }
        } }
    end
  end
end
