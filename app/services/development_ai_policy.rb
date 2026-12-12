# Explicit local development opt-in, independent of provider enablement.
# A production/test process, remote DB or mismatched target remains capped.
# This policy only removes allocation ceilings; it grants no action authority.
class DevelopmentAiPolicy
  def self.uncapped?
    return false unless Rails.env.development? && ENV["RC_LOCAL_AI_UNCAPPED"] == "true"

    expected = ENV["RC_LOCAL_AI_UNCAPPED_DB"]
    return false if expected.blank?

    config = AiSpendEntry.connection_db_config.configuration_hash
    config[:adapter] == "postgresql" &&
      config[:host] == "/var/run/postgresql" &&
      config[:database] == expected
  end
end
