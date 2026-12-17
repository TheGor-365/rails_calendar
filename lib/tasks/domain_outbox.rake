namespace :domain_outbox do
  desc "Deliver one explicitly enabled local professional-discovery outbox batch"
  task deliver_discovery: :environment do
    Rails.logger.level = Logger::WARN
    ActiveRecord::Base.logger = nil

    begin
      puts DomainOutbox::ScheduledDiscoveryDelivery.run_local!.to_json
    rescue StandardError => error
      # Only the exception class, not a potentially private SQL/payload message.
      abort "Discovery outbox worker stopped: #{error.class.name}"
    end
  end
end
