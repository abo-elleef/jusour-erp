# frozen_string_literal: true

# Puts supplier payments and credit notes recorded before matching existed on
# the supplier's open invoices, oldest first. Links only: no cash, balance or
# journal entry changes, and it stops if one would.
#
#   bin/rails accounting:match_vendor_payments          # preview, writes nothing
#   bin/rails accounting:match_vendor_payments[commit]  # writes
namespace :accounting do
  desc "Match unapplied supplier payments to open invoices, oldest first"
  task :match_vendor_payments, [:mode] => :environment do |_, args|
    commit = args[:mode] == "commit"
    money = ->(cents) { format("%.2f", cents / 100.0) }
    puts commit ? "WRITING" : "PREVIEW, nothing is saved"

    Company.find_each do |company|
      Current.company = company
      ActiveRecord::Base.transaction do
        books = lambda do
          [Treasury.order(:id).pluck(:id, :balance_cents), TreasuryTransaction.count, TreasuryTransaction.sum(:amount_cents),
           JournalEntryLine.joins(:journal_entry).where(journal_entries: { company_id: company.id })
                           .pick(Arel.sql("COUNT(*), SUM(debit_cents), SUM(credit_cents)")), Voucher.active.sum(:amount_cents)]
        end
        before = books.call

        Supplier.order(:name).each do |supplier|
          open_before = Accounting::MatchSupplierPaymentsService.open_invoices_for(supplier)
          next if open_before.empty?

          due_before = open_before.sum(&:balance_due_cents)
          Accounting::MatchSupplierPaymentsService.call(supplier)
          open_after = Accounting::MatchSupplierPaymentsService.open_invoices_for(supplier)
          due_after = open_after.sum(&:balance_due_cents)
          left = due_after - [supplier.ap_balance_cents, 0].max
          next if due_before == due_after && left.zero?

          puts "#{company.name} | #{supplier.name} | open #{open_before.size} -> #{open_after.size} | " \
               "due #{money[due_before]} -> #{money[due_after]} | we owe #{money[supplier.ap_balance_cents]}" \
               "#{" | CHECK BY HAND #{money[left]}" unless left.zero?}"
        end

        raise "Books changed for #{company.name}, nothing written" if books.call != before
        raise ActiveRecord::Rollback unless commit
      end
    end
  ensure
    Current.company = nil
  end
end
