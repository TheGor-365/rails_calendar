# Production-grade allocation for the paid xAI path, with a small explicit pilot envelope.
# A PostgreSQL transaction-level advisory lock serializes budget reservations across workers.
# Reserved + uncertain attempts count at their full allowance. All totals are integer USD ticks:
#   1 USD = 10_000_000_000 ticks.
# Provider invoices can still exceed an allowance, e.g. a completed response reports larger usage;
# the excess is recorded and all future calls are denied until the ledger is reconciled.
class AiSpendLedger
  class LimitReached < StandardError; end
  class ReplayBlocked < StandardError; end
  class Unavailable < StandardError; end

  USD_TICKS = 10_000_000_000
  TOTAL_CAP_TICKS = 2 * USD_TICKS
  DAILY_CAP_TICKS = USD_TICKS / 2
  PROJECT_CAP_TICKS = USD_TICKS / 2
  MONTHLY_CAP_TICKS = 2 * USD_TICKS
  PER_CALL_RESERVE_TICKS = USD_TICKS / 10
  ADVISORY_KEY = 20_261_113_051

  class << self
    def reserve!(project_intake: nil, professional_profile: nil, operation:, model:, request_digest:, invitation_draft_session: nil)
      raise Unavailable, "PostgreSQL required" unless AiSpendEntry.connection.adapter_name == "PostgreSQL"
      raise Unavailable, "Invalid request fingerprint" unless request_digest.match?(/\A[0-9a-f]{64}\z/)
      raise Unavailable, "Exactly one billable subject required" if project_intake.present? == professional_profile.present?

      if invitation_draft_session && (!professional_profile || professional_profile.workspace_id != invitation_draft_session.workspace_id)
        raise Unavailable, "Draft does not match billable subject"
      end

      AiSpendEntry.transaction do
        AiSpendEntry.connection.execute("SELECT pg_advisory_xact_lock(#{ADVISORY_KEY})")
        if AiSpendCarryforward.exists?(request_digest: request_digest)
          raise ReplayBlocked, "Historical request was billed; private result is not available"
        end
        existing = AiSpendEntry.find_by(request_digest: request_digest)
        if existing
          unless existing.project_intake_id == project_intake&.id && existing.professional_profile_id == professional_profile&.id &&
                 existing.invitation_draft_session_id == invitation_draft_session&.id && existing.operation == operation && existing.model == model
            raise ReplayBlocked, "Previous request belongs to another operation or subject"
          end
          raise ReplayBlocked, "Previous request has uncertain billing or is in progress" unless existing.status == "settled"
          return [existing, false]
        end

        reserve = PER_CALL_RESERVE_TICKS
        unless DevelopmentAiPolicy.uncapped?
          now = Time.current
          day_start = now.utc.beginning_of_day
          month_start = now.utc.beginning_of_month
          total = effective_sum(AiSpendEntry.all) + AiSpendCarryforward.sum(:charged_ticks)
          today = effective_sum(AiSpendEntry.where("created_at >= ?", day_start)) +
            AiSpendCarryforward.where("occurred_at >= ?", day_start).sum(:charged_ticks)
          monthly = effective_sum(AiSpendEntry.where("created_at >= ?", month_start)) +
            AiSpendCarryforward.where("occurred_at >= ?", month_start).sum(:charged_ticks)
          subject_scope = project_intake ? AiSpendEntry.where(project_intake_id: project_intake.id) :
                                           AiSpendEntry.where(professional_profile_id: professional_profile.id)
          project = effective_sum(subject_scope)
          if professional_profile
            project += AiSpendCarryforward.where(subject_kind: "profile",
              owner_user_id: professional_profile.workspace.owner_user_id).sum(:charged_ticks)
          end

          if invitation_draft_session && effective_sum(AiSpendEntry.where(invitation_draft_session_id: invitation_draft_session.id)) + reserve > InvitationDraft::SessionBudget.limit(invitation_draft_session)
            raise LimitReached, "Invitation session budget exhausted"
          end

          if total + reserve > TOTAL_CAP_TICKS ||
             today + reserve > DAILY_CAP_TICKS ||
             monthly + reserve > MONTHLY_CAP_TICKS ||
             project + reserve > PROJECT_CAP_TICKS
            raise LimitReached, "Pilot USD budget exhausted"
          end
        end

        entry = AiSpendEntry.create!(
          project_intake: project_intake, professional_profile: professional_profile,
          invitation_draft_session: invitation_draft_session,
          operation: operation, model: model,
          request_digest: request_digest, status: "reserved", reserved_ticks: reserve
        )
        [entry, true]
      end
    end

    def settle!(entry:, response:, result:)
      usage = response.fetch("usage")
      ticks = usage.fetch("cost_in_usd_ticks")
      unless ticks.is_a?(Integer) && ticks >= 0 && ticks <= USD_TICKS * 100
        raise Unavailable, "Invalid provider usage"
      end
      id = response["id"]
      id = nil unless id.is_a?(String) && id.bytesize <= 128
      raise Unavailable, "Invalid response data" unless result.is_a?(Hash)

      entry.with_lock do
        raise ReplayBlocked unless entry.status == "reserved"
        entry.update!(
          status: "settled", charged_ticks: ticks, provider_response_id: id,
          usage: usage.slice("input_tokens", "output_tokens", "total_tokens", "cost_in_usd_ticks"),
          result: result, resolved_at: Time.current
        )
      end
      result
    end

    def uncertain!(entry:)
      entry.with_lock do
        entry.update!(status: "uncertain", resolved_at: Time.current) if entry.status == "reserved"
      end
    end

    def cancelled!(entry:)
      entry.with_lock do
        entry.update!(status: "cancelled", reserved_ticks: 0, resolved_at: Time.current) if entry.status == "reserved"
      end
    end

    # Operator-only import of independently reconciled settled metadata. No public route,
    # no provider I/O, no result recovery, no automatic import during migration/boot.
    # Use the same lock as reservations so cross-table duplicate checks are atomic
    # for all supported writers. Exact repeats are idempotent; conflicts fail closed.
    def import_settled_history!(rows:)
      raise Unavailable, "PostgreSQL required" unless AiSpendEntry.connection.adapter_name == "PostgreSQL"
      keys = %i[request_digest subject_kind owner_user_id charged_ticks occurred_at]
      unless rows.is_a?(Array) && rows.size.between?(1, 250)
        raise Unavailable, "Historical import requires 1..250 settled metadata rows"
      end
      AiSpendEntry.transaction(requires_new: true) do
        AiSpendEntry.connection.execute("SELECT pg_advisory_xact_lock(#{ADVISORY_KEY})")
        imported = 0
        rows.each do |row|
          unless row.is_a?(Hash) && row.keys.all? { |key| key.is_a?(Symbol) } &&
                 row.keys.sort == keys.sort &&
                 row[:request_digest].is_a?(String) && row[:request_digest].match?(/\A[0-9a-f]{64}\z/) &&
                 row[:charged_ticks].is_a?(Integer) && row[:charged_ticks].between?(0, USD_TICKS * 100) &&
                 (row[:occurred_at].is_a?(Time) || row[:occurred_at].is_a?(ActiveSupport::TimeWithZone)) &&
                 row[:occurred_at] <= Time.current &&
                 ((row[:subject_kind] == "profile" && row[:owner_user_id].is_a?(Integer) && row[:owner_user_id].positive?) ||
                  (row[:subject_kind] == "retired_intake" && row[:owner_user_id].nil?))
            raise Unavailable, "Invalid historical charge metadata"
          end
          if AiSpendEntry.exists?(request_digest: row[:request_digest])
            raise ReplayBlocked, "Historical request overlaps the active ledger"
          end
          existing = AiSpendCarryforward.find_by(request_digest: row[:request_digest])
          if existing
            unless keys.all? { |key| existing.public_send(key) == row.fetch(key) }
              raise ReplayBlocked, "Historical charge conflicts with retained metadata"
            end
          else
            AiSpendCarryforward.create!(row)
            imported += 1
          end
        end
        imported
      end
    end

    def spend_summary
      {
        billed_ticks: AiSpendEntry.where(status: "settled").sum(:charged_ticks) + AiSpendCarryforward.sum(:charged_ticks),
        held_ticks: AiSpendEntry.where(status: %w[reserved uncertain]).sum(:reserved_ticks),
        cap_ticks: TOTAL_CAP_TICKS
      }
    end

    private

    def effective_sum(scope)
      scope.sum(Arel.sql("CASE WHEN status = 'settled' THEN COALESCE(charged_ticks, reserved_ticks) ELSE reserved_ticks END")).to_i
    end
  end
end


