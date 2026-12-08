# frozen_string_literal: true

namespace :customers do
  # One-time: give existing customers their first follow-up date, spread over
  # a window of working days per rep (Customers::FollowUpSpread). Preview by
  # default; APPLY=1 writes. Customers that already have a date are left as
  # they are, so it is safe to re-run.
  #
  #   bin/rails customers:spread_follow_ups COMPANY_ID=<uuid>                 # preview
  #   bin/rails customers:spread_follow_ups COMPANY_ID=<uuid> WINDOW_DAYS=30 APPLY=1
  desc "Spread first follow-up dates over each rep's customers (preview unless APPLY=1)"
  task spread_follow_ups: :environment do
    company = Company.find(ENV.fetch("COMPANY_ID"))
    Current.company = company
    window = ENV.fetch("WINDOW_DAYS", "30").to_i
    plan = Customers::FollowUpSpread.new(company, window_days: window)
    names = User.unscoped.where(id: plan.summary.keys).to_h { |u| [u.id, u.name] }

    puts "#{company.name}: #{plan.days.size} working days, #{plan.days.first} .. #{plan.days.last} (window #{window} days)"
    plan.summary.sort_by { |_, s| -s["customers"] }.each do |rep_id, s|
      puts format("  %-20s %5d customers  %s .. %s  %d-%d a day",
        names[rep_id], s["customers"], s["first"], s["last"], s["per_day_min"], s["per_day_max"])
    end
    puts "  skipped: #{plan.skipped.map { |reason, n| "#{reason} #{n}" }.join(', ').presence || 'none'}"

    if ENV["APPLY"] == "1"
      puts "Applied: #{plan.apply!} customer(s) got a follow-up date."
    else
      puts "Preview only — run again with APPLY=1 to write."
    end
  end

  # Moves dated follow-ups that are sooner than the cadence after the
  # customer's last sale to last sale + cadence (next working day). Preview
  # unless APPLY=1.
  #
  #   bin/rails customers:push_follow_ups_after_sale COMPANY_ID=<uuid> APPLY=1
  desc "Move follow-ups that are too soon after the last sale (preview unless APPLY=1)"
  task push_follow_ups_after_sale: :environment do
    company = Company.find(ENV.fetch("COMPANY_ID"))
    Current.company = company
    plan = Customers::FollowUpSpread.new(company)
    moves = plan.too_soon_after_sale
    puts "#{company.name}: #{moves.size} follow-up(s) sooner than the cadence after the last sale"
    moves.values.map(&:last).tally.sort.each { |date, n| puts "  -> #{date}: #{n}" }

    if ENV["APPLY"] == "1"
      puts "Applied: #{plan.push_too_soon_after_sale!} moved."
    else
      puts "Preview only — run again with APPLY=1 to write."
    end
  end
end
