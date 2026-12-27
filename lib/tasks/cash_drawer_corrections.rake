# frozen_string_literal: true

# One-off correction of a miscounted drawer that has already been reconciled and
# banked into its safe, after the business day has moved on (ReopenCashDrawer only
# works on the same day).
#
# Lowers the counted cash by AMOUNT pounds and re-posts what the count drives.
#   - A drawer closed before over/short documents (variance_documented false)
#     booked the count: its drawer_reconcile and drawer_deposit lines and their
#     journal entries are re-posted, and the safe ends AMOUNT lower.
#   - A documented drawer booked the expected cash, which doesn't change: its
#     over/short Income or shortage voucher is rebuilt for the new difference.
#     The Income's receipt voucher is raised on commit, so a dry run does not
#     show its effect on the safe's balance.
# The drawer treasury nets to the same as before. Expected cash, the payments
# and the orders are untouched.
#
# Two things are deliberately preserved:
#   - the session's updated_at: a counted drawer's order window ends at it
#     (CashDrawerSession#order_window), so touching it would pull later orders in;
#   - the original journal entry dates: the sync re-posts with Date.current.
#
# Dry run by default (everything runs, then rolls back). Pass "commit" to write:
#   bin/rails "accounting:correct_drawer_count[<session uuid>,400,<reason>]"
#   bin/rails "accounting:correct_drawer_count[<session uuid>,400,<reason>,commit]"
namespace :accounting do
  desc "Lower the counted cash of a reconciled drawer and re-post its treasury/journal entries"
  task :correct_drawer_count, %i[session_id amount reason commit] => :environment do |_t, args|
    commit = args[:commit].to_s == "commit"
    reduce_cents = (BigDecimal(args[:amount].to_s) * 100).to_i
    reason = args[:reason].to_s.strip
    abort "amount must be positive" unless reduce_cents.positive?
    abort "reason is required" if reason.blank?

    session = CashDrawerSession.unscoped.find(args[:session_id])
    previous_company = Current.company
    Current.company = session.company
    session = CashDrawerSession.find(session.id)

    warn(commit ? "== WRITING ==" : "== DRY RUN (pass commit as the 4th arg to write) ==")
    abort "drawer is #{session.status}, expected reconciled" unless session.status == "reconciled"

    new_counted = session.counted_cash_cents - reduce_cents
    abort "counted would go below zero" if new_counted.negative?

    fmt = ->(cents) { format("%.2f", cents.to_i / 100.0) }
    entries = lambda do
      JournalEntry.where(source_record_type: "CashDrawerSession", source_record_id: session.id)
                  .order(:id).map { |e| "    ##{e.entry_number} #{e.date} #{e.description} (#{fmt.call(e.lines.sum(:debit_cents))})" }
    end
    treasuries = [session.treasury, session.deposit_treasury].compact
    balances = -> { treasuries.map { |t| "    #{t.name}: #{fmt.call(t.reload.balance_cents)}" } }

    ActiveRecord::Base.transaction do
      before = {
        counted: session.counted_cash_cents, variance: session.variance_cents,
        updated_at: session.updated_at
      }
      warn "Drawer #{session.id} — #{session.user.name}, #{session.session_date}"
      warn "  counted  #{fmt.call(before[:counted])} → #{fmt.call(new_counted)}"
      warn "  variance #{fmt.call(before[:variance])} → #{fmt.call(before[:variance] - reduce_cents)}"
      warn "  balances before:", *balances.call
      warn "  journal before:", *entries.call

      dates = %w[reconcile deposit].index_with do |kind|
        JournalEntry.where(source_record_type: "CashDrawerSession", source_record_id: session.id)
                    .where("description LIKE ?", "%[#{kind}]%").pick(:date)
      end

      # update_columns: keeps updated_at, so the order window stays where it was.
      session.update_columns(
        counted_cash_cents: new_counted,
        variance_cents: before[:variance] - reduce_cents
      )

      ::Accounting::TreasuryLedgerService.sync_drawer_reconcile!(session)
      ::Accounting::TreasuryLedgerService.sync_drawer_deposit!(session)
      ::Accounting::DrawerVarianceDocuments.sync!(session, by: nil)

      dates.each do |kind, date|
        next unless date

        JournalEntry.where(source_record_type: "CashDrawerSession", source_record_id: session.id)
                    .where("description LIKE ?", "%[#{kind}]%")
                    .update_all(date: date)
      end

      raise "updated_at moved" unless session.reload.updated_at == before[:updated_at]

      AuditLogEntry.record!(
        action: "cash_drawer.count_corrected",
        record: session,
        changes_snapshot: {
          counted_before: before[:counted], counted_after: new_counted,
          variance_before: before[:variance], variance_after: session.variance_cents,
          reduced_by_cents: reduce_cents, reason: reason
        }
      )

      warn "  balances after:", *balances.call
      warn "  journal after:", *entries.call

      raise ActiveRecord::Rollback unless commit
    end
    warn(commit ? "== WRITTEN ==" : "== ROLLED BACK (dry run) ==")
  ensure
    Current.company = previous_company if defined?(previous_company)
  end
end

# Clean-up of the wallet entries that recounting a closed drawer used to post
# again (TreasuryLedgerService#sync_session_online_payments! now replaces them).
#
# For each drawer and wallet the treasury holds the true figure. Where the journal
# has more than one [online] entry, the earliest one equal to the treasury stays,
# so the date and number of the first close are kept, and the rest are removed.
# A drawer whose entries match nothing in the treasury is listed and left alone.
# Treasury balances are never touched. Safe to run twice.
#
# Lists only by default. Pass "commit" to delete:
#   bin/rails accounting:remove_repeated_wallet_entries
#   bin/rails "accounting:remove_repeated_wallet_entries[commit]"
namespace :accounting do
  desc "List (or, with commit, remove) wallet journal entries repeated by drawer recounts"
  task :remove_repeated_wallet_entries, %i[commit] => :environment do |_t, args|
    abort "unknown argument #{args[:commit].inspect}, only commit is accepted" unless [nil, "", "commit"].include?(args[:commit])
    commit = args[:commit] == "commit"
    previous_company = Current.company
    fmt = ->(cents) { format("%.2f", cents.to_i / 100.0) }

    warn(commit ? "== WRITING ==" : "== LIST ONLY (pass commit to delete) ==")

    Company.order(:name).each do |company|
      Current.company = company
      removed = []
      skipped = 0

      ActiveRecord::Base.transaction do
        online = JournalEntry.where(source_record_type: "CashDrawerSession").where("description LIKE ?", "%[online]")
        repeated = online.includes(:lines).order(:created_at, :entry_number)
                         .group_by { |e| [e.source_record_id, e.lines.find { |l| l.debit_cents.positive? }&.treasury_id] }
                         .select { |_, entries| entries.many? }
        next if repeated.empty?

        warn "", company.name
        repeated.each do |(session_id, treasury_id), entries|
          session = CashDrawerSession.lock.find(session_id)
          wallet = Treasury.find_by(id: treasury_id)
          held = TreasuryTransaction.where(source_record: session, treasury_id: treasury_id, kind: "online_payment")
                                    .sum(:amount_cents)
          label = "#{session.session_date} #{session.user.name} — #{wallet&.name}"
          keep = entries.find { |e| e.total_debits_cents == held }
          if keep.nil?
            skipped += 1
            warn "  SKIP #{label}: treasury #{fmt.call(held)}, entries " \
                 "#{entries.map { |e| "#{e.entry_number} #{fmt.call(e.total_debits_cents)}" }.join(', ')}"
            next
          end

          extra = entries - [keep]
          warn "  #{label}: keep #{keep.entry_number} #{fmt.call(held)}, remove " \
               "#{extra.map { |e| "#{e.entry_number} #{e.date} #{fmt.call(e.total_debits_cents)}" }.join(', ')}"
          # Amounts are read now: a destroyed entry has no lines left to add up.
          removed.concat(extra.map { |e| [e.date.strftime("%Y-%m"), e.total_debits_cents] })
          next unless commit

          AuditLogEntry.record!(
            action: "cash_drawer.repeated_wallet_entries_removed",
            record: session,
            changes_snapshot: {
              treasury: wallet&.name, kept: keep.entry_number,
              removed: extra.map { |e| { number: e.entry_number, date: e.date, amount_cents: e.total_debits_cents } }
            }
          )
          extra.each(&:destroy!)
        end

        removed.group_by(&:first).sort.each do |month, rows|
          warn "  #{month}: #{rows.size} entries, #{fmt.call(rows.sum(&:last))}"
        end
        warn "  total #{commit ? 'removed' : 'to remove'}: #{removed.size} entries, " \
             "#{fmt.call(removed.sum(&:last))}, skipped #{skipped}"
      end
    end

    warn "", (commit ? "== WRITTEN ==" : "== NOTHING WAS CHANGED ==")
  ensure
    Current.company = previous_company
  end
end
