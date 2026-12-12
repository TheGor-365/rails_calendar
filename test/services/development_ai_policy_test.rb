require "test_helper"

class DevelopmentAiPolicyTest < ActiveSupport::TestCase
  test "uncapped policy requires development explicit opt-in and exact local socket database" do
    old_flag = ENV["RC_LOCAL_AI_UNCAPPED"]
    old_db = ENV["RC_LOCAL_AI_UNCAPPED_DB"]
    ENV["RC_LOCAL_AI_UNCAPPED"] = "true"
    ENV["RC_LOCAL_AI_UNCAPPED_DB"] = "isolated_development_fixture"
    local = { adapter: "postgresql", host: "/var/run/postgresql", database: "isolated_development_fixture" }
    check = lambda do |environment, config|
      Rails.stub(:env, ActiveSupport::StringInquirer.new(environment)) do
        AiSpendEntry.stub(:connection_db_config, Struct.new(:configuration_hash).new(config)) do
          DevelopmentAiPolicy.uncapped?
        end
      end
    end
    assert check.call("development", local)
    refute check.call("production", local)
    refute check.call("test", local)
    refute check.call("development", local.merge(host: "remote.example.test"))
    refute check.call("development", local.merge(database: "other_database"))
    refute check.call("development", local.merge(adapter: "sqlite3"))
    ENV["RC_LOCAL_AI_UNCAPPED_DB"] = nil
    refute check.call("development", local)
    ENV["RC_LOCAL_AI_UNCAPPED_DB"] = "isolated_development_fixture"
    ENV["RC_LOCAL_AI_UNCAPPED"] = nil
    refute check.call("development", local)
  ensure
    ENV["RC_LOCAL_AI_UNCAPPED"] = old_flag
    ENV["RC_LOCAL_AI_UNCAPPED_DB"] = old_db
  end
end
