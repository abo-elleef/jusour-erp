# frozen_string_literal: true

# Daily summary email to owners and managers, sent at noon in each company's
# time zone about the business day before. Run it often (Heroku Scheduler
# every 10 minutes or hourly): it queues a company once its clock passes noon,
# and only once per day.
#
#   bin/rails accounting:day_summary           # companies due now
#   bin/rails "accounting:day_summary[force]"  # every company, now (resends)
namespace :accounting do
  desc "Queue the daily summary email for companies past noon that have not had it today"
  task :day_summary, %i[force] => :environment do |_t, args|
    queued = Accounting::DaySummaryJob.enqueue_due(force: args[:force] == "force")
    puts "Queued the daily summary email for #{queued} compan#{queued == 1 ? 'y' : 'ies'}."
  end
end
