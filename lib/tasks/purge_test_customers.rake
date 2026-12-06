# frozen_string_literal: true

# Removes test customers and everything they touched (invoices, stock, treasury,
# journal, tickets, activities, their lead). See Customers::PurgeTestData.
#
# Dry run (default — runs every step, prints the report, rolls back):
#   IDS=b6253508-2ea2-49e2-8bff-e409b42152b8,<another id> bin/rails customers:purge_test
#
# Apply:
#   IDS=... APPLY=1 bin/rails customers:purge_test
#
# KEEP_LEAD=1 keeps the lead each customer came from (only unlinks it).
namespace :customers do
  desc "Purge test customers and all their data (dry run unless APPLY=1)"
  task purge_test: :environment do
    ids = ENV.fetch("IDS") { abort "Set IDS=<customer uuid>[,<uuid>...]" }.split(",").map(&:strip).reject(&:blank?)
    apply = ENV["APPLY"] == "1"
    keep_lead = ENV["KEEP_LEAD"] == "1"

    puts "DB:   #{ActiveRecord::Base.connection_db_config.database}"
    puts "Mode: #{apply ? 'APPLY' : 'DRY RUN (nothing is saved; APPLY=1 to write)'}"

    ids.each do |id|
      customer = Customer.unscoped.find_by(id: id)
      if customer.nil?
        puts "\n#{id}: not found"
        next
      end

      result = Customers::PurgeTestData.new(customer, apply: apply, keep_lead: keep_lead).call
      puts "\n#{result.customer_label}"
      result.log.each { |line| puts "  #{line}" }
    rescue Customers::PurgeTestData::Refused => e
      puts "\n#{e.message}"
    end
  end
end
