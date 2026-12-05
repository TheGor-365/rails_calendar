require "securerandom"

module InvitationDraft
  # All checkpoint mutations and canonical selection saves serialize on the
  # same parent row. Random version prevents ABA after discard/recreate.
  class SelectionRecovery
    def initialize(owner:, draft:)
      @draft = draft
      @owner = owner
      raise InvitationDraftSession::Conflict unless draft.workspace.owner_user_id == owner.id
    end

    def read
      @draft.with_lock do
        row = checkpoint
        next nil unless row
        projection(row, restorable: current?(row))
      end
    end

    def save!(base_revision:, expected_version:, input:, locale:)
      @draft.with_lock do
        raise InvitationDraftSession::Conflict unless @draft.selection_editable? &&
          base_revision.is_a?(Integer) && base_revision == @draft.lock_version
        row = checkpoint
        raise InvitationDraftSession::Conflict unless row&.version == expected_version
        raise InvitationDraftSession::Conflict if row && !current?(row)
        selection = catalog
        digest = selection.catalog(locale: @draft.locale).fetch(:digest)
        raise InvitationDraftSession::Conflict unless digest == @draft.selection_seed["catalog_digest"]
        payload = selection.checkpoint_payload!(input, locale: locale)
        row ||= InvitationSelectionCheckpoint.new(invitation_draft_session: @draft)
        # Replay identical content with current version without creating a new revision.
        unless row.persisted? && row.selection_payload == payload && row.locale == locale
          row.update!(base_revision: base_revision, version: SecureRandom.hex(16),
            catalog_digest: digest, locale: locale, selection_payload: payload)
        end
        projection(row, restorable: true)
      end
    rescue Context::Unavailable
      raise InvitationDraftSession::Conflict
    end

    def discard!(expected_version:)
      @draft.with_lock do
        row = checkpoint
        raise InvitationDraftSession::Conflict unless row && row.version == expected_version
        row.destroy!
      end
    end

    private

    def checkpoint
      InvitationSelectionCheckpoint.find_by(invitation_draft_session_id: @draft.id)
    end

    def catalog
      Selection.new(owner: @owner, workspace: @draft.workspace)
    end

    def current?(row)
      @draft.selection_editable? && row.base_revision == @draft.lock_version &&
        row.catalog_digest == @draft.selection_seed["catalog_digest"] &&
        row.catalog_digest == catalog.catalog(locale: @draft.locale).fetch(:digest)
    rescue Context::Unavailable
      false
    end

    def projection(row, restorable:)
      { version: row.version, base_revision: row.base_revision, catalog_digest: row.catalog_digest,
        locale: row.locale, updated_at: row.updated_at, restorable: restorable, selection: row.selection_payload }
    end
  end
end
