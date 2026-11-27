# frozen_string_literal: true

# Weekly Menu trends email to owners. Run it once a day, early morning (Heroku
# Scheduler, cron): it only queues companies whose week starts today in their
# own time zone, so each company gets one email a week.
#
#   bin/rails accounting:menu_trends_digest           # companies due today
#   bin/rails "accounting:menu_trends_digest[force]"  # every company, now
namespace :accounting do
  desc "Queue the weekly Menu trends email for companies whose week starts today"
  task :menu_trends_digest, %i[force] => :environment do |_t, args|
    queued = Accounting::MenuTrendsDigestJob.enqueue_due(force: args[:force] == "force")
    puts "Queued the Menu trends email for #{queued} compan#{queued == 1 ? 'y' : 'ies'}."
  end
end
