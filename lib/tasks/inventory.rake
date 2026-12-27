# frozen_string_literal: true

namespace :inventory do
  desc "Reconcile every ingredient's quantity_on_hand to the sum of its location quantities"
  task reconcile_on_hand: :environment do
    updated = 0
    Ingredient.unscoped.find_each do |ingredient|
      total = ingredient.ingredient_locations.sum(:quantity_on_hand)
      next if ingredient.quantity_on_hand.to_d == total.to_d

      ingredient.update_column(:quantity_on_hand, total)
      updated += 1
    end
    puts "Reconciled #{updated} ingredient(s) to their location totals."
  end

  desc "Back-fill balance_after on historical stock adjustments by replaying each ingredient+location sequence backwards from the current on-hand"
  task backfill_balance_after: :environment do
    updated = 0
    skipped = 0

    # Group adjustments by (ingredient_id, location_id).
    # nil location_id = global (no location scope).
    combos = StockAdjustment
      .where(balance_after: nil)
      .select(:ingredient_id, :location_id)
      .distinct
      .map { |r| [r.ingredient_id, r.location_id] }

    puts "Backfilling #{combos.size} ingredient+location combination(s)…"

    combos.each do |(ingredient_id, location_id)|
      ingredient = Ingredient.unscoped.find_by(id: ingredient_id)
      unless ingredient
        skipped += 1
        next
      end

      # Current authoritative balance for this scope.
      current_balance =
        if location_id.present?
          il = IngredientLocation.find_by(ingredient_id: ingredient_id, location_id: location_id)
          il&.quantity_on_hand.to_d
        else
          ingredient.quantity_on_hand.to_d
        end

      # Walk adjustments newest → oldest. balance_after of the newest = current_balance.
      # Then step back: balance before = balance_after - delta.
      adjustments = StockAdjustment
        .where(ingredient_id: ingredient_id, location_id: location_id)
        .order(created_at: :desc, id: :desc)

      running = current_balance
      rows = []
      adjustments.each do |adj|
        rows << { id: adj.id, balance_after: running }
        running = running - adj.quantity_delta.to_d
      end

      # Bulk-update in one shot per combo.
      rows.each do |row|
        StockAdjustment.where(id: row[:id]).update_all(balance_after: row[:balance_after])
      end
      updated += rows.size
    end

    puts "Done — #{updated} adjustment(s) updated, #{skipped} skipped (missing ingredient)."
  end

  # Refresh the master cost of manufactured ingredients from the weighted average
  # of their own remaining stock batches.
  #
  # Production runs and reversals sync their own output, but sales, transfers and
  # stock takes all draw batches down and move the average without touching the
  # ingredient — so this nightly sweep is what actually keeps the number honest,
  # and it makes every other trigger self-healing within a day.
  #
  #   bin/rails inventory:sync_manufactured_costs
  #
  # Schedule it at 04:30 UTC on Heroku Scheduler. The intent is 6:30 AM Cairo,
  # just past the BusinessDay boundary of 6 AM, so the previous day's production
  # is settled before the average is taken. Scheduler runs in UTC and Cairo shifts
  # with DST (UTC+2 winter, UTC+3 summer), so 04:30 UTC lands at 06:30 in winter
  # and 07:30 in summer — always after the boundary. Do NOT use 03:30 UTC: that
  # fires at 05:30 Cairo in winter, before the day has rolled over.
  #
  # Safe to re-run: it only writes when the average has actually moved, never
  # writes zero, and never touches a cost someone owns by hand (cost_source
  # "manual").
  # Records the production of templates marked automatic at a branch, for the
  # business day that just ended (and the two before it, to heal a missed night).
  # Runs first in sync_manufactured_costs, so it needs no Scheduler entry of its
  # own, and before accounting:post_daily_sales costs the day.
  #
  # Branches with manual business days record theirs when the day is closed
  # (Accounting::AdvanceBusinessDay). Safe to re-run.
  #
  #   bin/rails inventory:record_automatic_manufacturing
  #   bin/rails "inventory:record_automatic_manufacturing[2026-12-20]"
  desc "Record production for templates marked automatic at a branch"
  task :record_automatic_manufacturing, %i[date] => :environment do |_t, args|
    recorded = 0

    Company.find_each do |company|
      previous = Current.company
      Current.company = company
      begin
        Location.active.branches.ordered.each do |location|
          next if BusinessDay.manual?(location: location)

          through = args[:date].present? ? Date.parse(args[:date]) : BusinessDay.current_date(location: location) - 1
          runs = Inventory::AutomaticManufacturingService.catch_up(location: location, through: through)
          recorded += runs.size
        rescue StandardError => e
          # One branch must not stop the others, or the cost refresh after this.
          Rollbar.error(e, location_id: location.id) if defined?(Rollbar)
          puts "#{company.name} / #{location.name}: failed (#{e.class}: #{e.message})"
        end
      ensure
        Current.company = previous
      end
    end

    puts "Recorded #{recorded} automatic production run(s)."
  end

  desc "Refresh derived costs for manufactured ingredients from their stock batches"
  task sync_manufactured_costs: %i[environment record_automatic_manufacturing] do
    changed = 0
    examined = 0

    Company.find_each do |company|
      previous = Current.company
      Current.company = company
      begin
        results = Inventory::SyncManufacturedCostService.call_for_company
        next if results.empty?

        examined += results.size
        moved = results.select(&:changed?)
        changed += moved.size

        puts "#{company.name}: #{moved.size} changed of #{results.size} derived"
        moved.sort_by { |r| -r.new_cents }.each do |result|
          puts format("  %-30s %10.2f -> %10.2f  (%d batches)",
            result.ingredient.name,
            result.previous_cents / 100.0,
            result.new_cents / 100.0,
            result.batch_count)
        end
      ensure
        Current.company = previous
      end
    end

    puts "Done — #{changed} cost(s) updated across #{examined} derived ingredient(s)."
  end

  # Fills unit_cost_cents on stock movements recorded before it existed — exact
  # from batches and transfer pairs where history kept the cost, otherwise
  # reconstructed as the running average at the time (see
  # Inventory::MovementCostBackfill). Safe to re-run.
  #
  #   bin/rails inventory:backfill_movement_costs
  desc "Back-fill unit_cost_cents on historical stock movements"
  task backfill_movement_costs: :environment do
    result = Inventory::MovementCostBackfill.call
    puts "Exact from batch: #{result.linked + result.self_created} " \
         "(#{result.linked} linked, #{result.self_created} self-created)."
    puts "Exact from the paired transfer arrival: #{result.transfers}."
    puts "Reconstructed at the running average of the time: #{result.estimated}."
    left = StockAdjustment.where(unit_cost_cents: nil).count
    puts "Still without a cost: #{left}." if left.positive?
  end

  desc "Link old stock movements to their order / invoice / run / stock take (dry run; APPLY=1 to save)"
  task backfill_adjustment_sources: :environment do
    apply = ENV["APPLY"] == "1"
    result = Inventory::BackfillAdjustmentSources.call(apply: apply)
    puts apply ? "Linked:" : "Would link (dry run, APPLY=1 to save):"
    result.linked.sort.each { |type, count| puts "  #{type}: #{count}" }
    puts "No matching document:" if result.unmatched.any?
    result.unmatched.sort.each do |type, count|
      puts "  #{type}: #{count}  e.g. #{result.examples[type].inspect}"
    end
  end

  desc "Re-link sales draw-downs linked to an order created after them (dry run; APPLY=1 to save)"
  task relink_adjustment_orders: :environment do
    apply = ENV["APPLY"] == "1"
    result = Inventory::BackfillAdjustmentSources.call(apply: apply, relink_orders: true)
    puts apply ? "Re-linked:" : "Would re-link (dry run, APPLY=1 to save):"
    result.linked.sort.each { |type, count| puts "  #{type}: #{count}" }
    puts(apply ? "Link cleared, no matching order:" : "Would clear the link, no matching order:") if result.unmatched.any?
    result.unmatched.sort.each do |type, count|
      puts "  #{type}: #{count}  e.g. #{result.examples[type].inspect}"
    end
  end
end

namespace :inventory do
  desc "Bring stock batches back to max(0, balance) per ingredient+location " \
       "(dry run; APPLY=1 to save; COMPANY_ID / LOCATION_ID to narrow; VERBOSE=1 lists every batch change)"
  task resync_batches: :environment do
    apply = ENV["APPLY"] == "1"
    verbose = ENV["VERBOSE"] == "1"

    pairs = IngredientLocation.pluck(:ingredient_id, :location_id) |
            StockBatch.distinct.pluck(:ingredient_id, :location_id)
    pairs.select! { |_, loc| loc.to_s == ENV["LOCATION_ID"] } if ENV["LOCATION_ID"].present?
    ingredients = Ingredient.unscoped.where(id: pairs.map(&:first).uniq)
    ingredients = ingredients.where(company_id: ENV["COMPANY_ID"]) if ENV["COMPANY_ID"].present?
    ingredients = ingredients.index_by(&:id)
    locations = Location.unscoped.where(id: pairs.map(&:last).compact.uniq).index_by(&:id)
    companies = Company.where(id: ingredients.values.map(&:company_id).uniq).pluck(:id, :name).to_h

    totals = Hash.new { |h, k| h[k] = { items: 0, trimmed: 0.to_d, trimmed_value: 0.to_d, added: 0.to_d, expired_trimmed: 0.to_d } }
    puts apply ? "APPLYING batch resync" : "DRY RUN (APPLY=1 to save)"

    pairs.sort_by { |ing, loc| [ingredients[ing]&.company_id.to_s, loc.to_s, ingredients[ing]&.name.to_s] }.each do |ing_id, loc_id|
      ingredient = ingredients[ing_id] or next
      location = loc_id && locations[loc_id]
      next if loc_id && location.nil?

      service = Inventory::ResyncLocationBatches.new(ingredient: ingredient, location: location)
      result = apply ? service.call : service.plan
      next unless result.changed?

      key = "#{companies[ingredient.company_id]} | #{location&.name || '(no location)'}"
      t = totals[key]
      t[:items] += 1
      t[:trimmed] += result.trimmed
      t[:trimmed_value] += result.changes.sum { |c| [c.from - c.to, 0].max * StockBatch.find(c.batch_id).cost_per_unit_cents.to_d } / 100
      t[:expired_trimmed] += result.changes.select { |c| c.expires_on && c.expires_on < Date.current }.sum { |c| c.from - c.to }
      t[:added] += result.added.to_d

      line = "#{location&.name || '(no location)'} | #{ingredient.name} | balance #{result.balance.round(3).to_s('F')} | " \
             "batches #{result.batches_before.round(3).to_s('F')} -> #{result.target.round(3).to_s('F')}"
      line += " | adds #{result.added.round(3).to_s('F')}" if result.added
      puts line
      next unless verbose

      result.changes.each do |c|
        puts "    #{c.batch_reference.presence || c.batch_id} received #{c.received_on} expires #{c.expires_on || '-'}: " \
             "#{c.from.round(3).to_s('F')} -> #{c.to.round(3).to_s('F')}"
      end
    end

    puts "\nSummary (company | location: items, quantity trimmed, of which expired, value trimmed EGP, quantity added)"
    totals.each do |key, t|
      puts "#{key}: #{t[:items]} items, trimmed #{t[:trimmed].round(3).to_s('F')}, expired #{t[:expired_trimmed].round(3).to_s('F')}, " \
           "value #{t[:trimmed_value].round}, added #{t[:added].round(3).to_s('F')}"
    end
  end

  # Step 2 of the running-average plan: start every ingredient's running
  # average from its stock on hand (see Inventory::RunningAverageCost). Writes
  # only ingredients.average_cost_cents, which nothing reads yet.
  #
  #   bin/rails inventory:seed_running_average           # dry run: prints only
  #   WRITE=1 bin/rails inventory:seed_running_average   # writes
  #
  # Re-runnable: it starts the average over from the stock on hand, so run it
  # again right before the switch-over, after the batch price check is clean.
  desc "Start each ingredient's running average cost from its stock on hand (WRITE=1 to save)"
  task seed_running_average: :environment do
    write = ENV["WRITE"] == "1"
    puts write ? "Writing running averages" : "Dry run (WRITE=1 to save)"

    Company.find_each do |company|
      previous = Current.company
      Current.company = company
      begin
        seeds = Inventory::RunningAverageCost.seed(dry_run: !write)
        next if seeds.empty?

        by_source = seeds.group_by(&:source).transform_values(&:size)
        puts "#{company.name}: #{seeds.size} ingredients #{by_source.inspect}, #{seeds.count(&:changed?)} changed"
        seeds.select { |s| s.source == "stock" }
          .sort_by { |s| -((s.average_cents - s.ingredient.cost_per_unit_cents.to_d).abs * s.on_hand) }
          .first(15).each do |s|
            puts format("  %-32s typed %12.4f  average %12.4f", s.ingredient.name.strip,
              s.ingredient.cost_per_unit_cents.to_d / 100, s.average_cents / 100)
          end
      ensure
        Current.company = previous
      end
    end
  end

  # One-off after the 2026-12-20 fix: running averages that a main unit change
  # left in the old unit (see Inventory::RepairConvertedAverages).
  #
  #   bin/rails inventory:repair_converted_averages           # dry run: prints only
  #   WRITE=1 bin/rails inventory:repair_converted_averages   # writes
  #
  # Re-runnable: a repaired ingredient is no longer listed. Days already costed
  # with a wrong cost need accounting:rebuild_daily_cogs afterwards.
  desc "Repair running averages left in the old unit by a main unit change (WRITE=1 to save)"
  task repair_converted_averages: :environment do
    write = ENV["WRITE"] == "1"
    puts write ? "Writing repaired averages" : "Dry run (WRITE=1 to save)"
    pounds = ->(cents) { cents ? format("%.6f", cents.to_d / 100) : "?" }

    Company.find_each do |company|
      previous = Current.company
      Current.company = company
      begin
        repair = Inventory::RepairConvertedAverages.new
        next if repair.rows.empty?

        runs = repair.suspect_runs
        puts "#{company.name}: #{repair.rows.group_by(&:kind).transform_values(&:size).inspect}"
        repair.rows.sort_by { |r| [r.cost_wrong? ? 0 : 1, r.kind.to_s, r.ingredient.name] }.each do |r|
          puts "  #{r.kind}#{' COST WRONG NOW' if r.cost_wrong?} | #{r.ingredient.name.strip} | " \
               "cost #{pounds.call(r.cost_cents)} | average #{pounds.call(r.average_cents)} -> " \
               "#{pounds.call(r.new_cents)}#{" (#{r.source})" if r.source}"
        end
        runs.each do |s|
          puts "  batch to check | #{s.run.run_number} | #{s.output.name.strip} | " \
               "#{pounds.call(s.batch_cents)}, expected about #{pounds.call(s.expected_cents)}"
        end
        puts "  #{repair.apply!.size} repaired" if write
      ensure
        Current.company = previous
      end
    end
  end
end

namespace :inventory do
  # Daily, from Heroku Scheduler: one "N items are low" notification per owner
  # and manager in each company that has something at or below its reorder
  # level (Inventory::LowStockDigestJob). Run it in the morning before service:
  # 07:00 UTC is 09:00 Cairo in winter, 10:00 in summer.
  desc "Send the daily low-stock summary notification"
  task low_stock_digest: :environment do
    Inventory::LowStockDigestJob.perform_now
  end
end
