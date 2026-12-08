module DomainOutbox
  # Local, explicitly enabled, one-shot delivery of already committed J2
  # discovery envelopes. No jobs in process memory, provider, historical
  # backfill, client draft, publication, mail or manual replay authorization.
  class ScheduledDiscoveryDelivery
    class Disabled < StandardError; end

    BATCH_LIMIT = 25
    ADVISORY_KEY = 20_261_208_151
    ENABLE_FLAG = "RC_OUTBOX_DISCOVERY_WORKER_ENABLED".freeze

    def self.run_local!
      raise Disabled, "local development worker only" unless Rails.env.development?
      ensure_enabled!
      local_database_guard!
      owner_id = ENV["RC_OUTBOX_WORKER_OWNER_ID"].to_s
      raise Disabled, "explicit owner required" unless owner_id.match?(/\A[1-9][0-9]{0,17}\z/)

      run!(owner: User.find_by(id: Integer(owner_id, 10)))
    end

    def self.run!(owner:, now: Time.current)
      ensure_enabled!
      local_database_guard! if Rails.env.development?
      raise ArgumentError, "persisted owner required" unless owner.is_a?(User) && owner.persisted?

      workspace = OperatorAccess.workspace_for!(owner: owner.reload)

      DomainOutboxEvent.connection_pool.with_connection do |connection|
        raise Disabled, "PostgreSQL required" unless connection.adapter_name == "PostgreSQL"

        # A session lock (not a surrounding transaction) preserves the
        # replayer's separate row transactions and rollback semantics.
        # Disconnect/process exit also releases the lock.
        acquired = connection.select_value("SELECT pg_try_advisory_lock(#{ADVISORY_KEY})")
        return empty_result("busy") unless acquired == true

        begin
          # Never clear or take over an unfinished supervised command.
          # If an explicit manual command starts concurrently after this
          # check, the existing row lock and attempt guards still arbitrate
          # delivery; this does not replace its separate operator audit.
          if OwnerOutboxReplayRun.exists?(workspace_id: workspace.id, state: "running")
            return empty_result("manual_replay_pending")
          end

          result = Replayer.run!(workspace: workspace, limit: BATCH_LIMIT,
            now: now, family: :professional_discovery)
          { status: "completed", **result }
        ensure
          connection.select_value("SELECT pg_advisory_unlock(#{ADVISORY_KEY})")
        end
      end
    end

    def self.ensure_enabled!
      unless (Rails.env.development? || Rails.env.test?) && ENV[ENABLE_FLAG] == "true"
        raise Disabled, "discovery worker disabled"
      end
    end
    private_class_method :ensure_enabled!

    def self.local_database_guard!
      database = ENV["RC_OUTBOX_WORKER_DATABASE"].to_s
      role = ENV["RC_OUTBOX_WORKER_DB_ROLE"].to_s
      unless Rails.env.development? && database.present? && role.present? &&
          ENV["DATABASE_URL"].blank? && ENV["RC_LOCAL_DEV_DATABASE_URL"].present? &&
          ENV["RC_GROK_ENABLED"] == "false" && ENV["XAI_API_KEY"].blank?
        raise Disabled, "explicit local database and provider-off context required"
      end

      DomainOutboxEvent.connection_pool.with_connection do |connection|
        unless connection.adapter_name == "PostgreSQL" &&
            connection.select_value("SELECT current_database()") == database &&
            connection.select_value("SELECT current_user") == role &&
            connection.select_value("SELECT inet_server_addr() IS NULL") == true &&
            connection.select_value("SHOW transaction_read_only") == "off"
          raise Disabled, "local database identity mismatch"
        end
      end
    end
    private_class_method :local_database_guard!

    def self.empty_result(status)
      { status: status, attempted: 0, delivered: 0, failed: 0 }
    end
    private_class_method :empty_result
  end
end
