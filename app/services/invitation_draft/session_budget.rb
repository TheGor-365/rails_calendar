module InvitationDraft
  # A lifetime allocation cap for this draft, subordinate to the existing
  # global/profile/daily caps. Authorization expires; renewal never resets spend.
  # Actual provider invoices can exceed the reserved allowance.
  class SessionBudget
    LIMITS_CENTS = [10, 20, 30, 40, 50].freeze

    def self.authorized?(draft, consent)
      consent == true || (consent.nil? && draft&.ai_authorized_until&.future?)
    end

    def self.limit(draft)
      draft.ai_budget_ticks || AiSpendLedger::PROJECT_CAP_TICKS
    end

    def self.summary(draft)
      scope = draft.ai_spend_entries
      billed = scope.where(status: "settled").sum(:charged_ticks)
      held = scope.where(status: %w[reserved uncertain]).sum(:reserved_ticks)
      { limit_ticks: limit(draft), billed_ticks: billed, held_ticks: held,
        remaining_ticks: [limit(draft) - billed - held, 0].max,
        authorized_until: draft.ai_authorized_until,
        authorized: !!draft.ai_authorized_until&.future? }
    end

    def self.authorize!(draft, revision:, cents:, consent:)
      unless consent == true && cents.is_a?(Integer) && LIMITS_CENTS.include?(cents)
        raise InvitationDraftSession::Invalid, "Explicit bounded AI authorization required"
      end
      draft.with_lock do
        raise InvitationDraftSession::Conflict unless revision.is_a?(Integer) && draft.lock_version == revision
        raise InvitationDraftSession::Conflict if draft.ai_operation_pending?
        ticks = cents * (AiSpendLedger::USD_TICKS / 100)
        spent = summary(draft)
        raise InvitationDraftSession::Invalid if ticks < spent[:billed_ticks] + spent[:held_ticks]
        draft.update!(ai_budget_ticks: ticks, ai_authorized_until: 24.hours.from_now)
      end
    end

    def self.revoke!(draft, revision:)
      draft.with_lock do
        raise InvitationDraftSession::Conflict unless revision.is_a?(Integer) && draft.lock_version == revision
        raise InvitationDraftSession::Conflict if draft.ai_operation_pending?
        draft.update!(ai_authorized_until: nil)
      end
    end

    # Reserve under the draft lock and the existing ledger advisory lock. The
    # operation-specific guard is checked before billing, not after network I/O.
    def self.reserve!(draft:, consent:, **attributes)
      draft.with_lock do
        raise AiSpendLedger::Unavailable unless authorized?(draft, consent)
        yield if block_given?
        AiSpendLedger.reserve!(**attributes, invitation_draft_session: draft)
      end
    end
  end
end
