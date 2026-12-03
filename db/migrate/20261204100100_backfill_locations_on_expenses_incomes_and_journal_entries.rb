# frozen_string_literal: true

# Gives existing rows the branch they already had through their source record:
# POS daily sales (source = the location), drawer over/short documents, vendor
# invoices and their freight, customer invoices and credit notes, orders.
# Anything entered by hand stays company-wide.
#
# Raw SQL only — a migration must not depend on app models.
class BackfillLocationsOnExpensesIncomesAndJournalEntries < ActiveRecord::Migration[7.1]
  # source_record_type => table holding a location_id for it
  SOURCE_TABLES = {
    "VendorInvoice"     => "vendor_invoices",
    "VendorCreditNote"  => "vendor_credit_notes",
    "CustomerInvoice"   => "customer_invoices",
    "CreditNote"        => "credit_notes",
    "Order"             => "orders",
    "CashDrawerSession" => "cash_drawer_sessions",
    "FixedAsset"        => "fixed_assets"
  }.freeze

  def up
    %w[expenses incomes].each do |table|
      execute <<~SQL
        UPDATE #{table} SET location_id = source_record_id
        WHERE location_id IS NULL AND source_record_type = 'Location'
      SQL
      SOURCE_TABLES.each do |type, source_table|
        execute <<~SQL
          UPDATE #{table} t SET location_id = s.location_id
          FROM #{source_table} s
          WHERE t.location_id IS NULL AND t.source_record_type = '#{type}'
            AND t.source_record_id = s.id AND s.location_id IS NOT NULL
        SQL
      end
    end

    # Import shipment costs write an expense with no source record; the
    # shipment says where the goods went.
    execute <<~SQL
      UPDATE expenses e SET location_id = sh.location_id
      FROM shipment_costs sc
      JOIN import_shipments sh ON sh.id = sc.import_shipment_id
      WHERE e.location_id IS NULL AND sc.expense_id = e.id AND sh.location_id IS NOT NULL
    SQL

    execute <<~SQL
      UPDATE journal_entries SET location_id = source_record_id
      WHERE location_id IS NULL AND source_record_type = 'Location'
    SQL
    SOURCE_TABLES.merge("Expense" => "expenses", "Income" => "incomes").each do |type, source_table|
      execute <<~SQL
        UPDATE journal_entries je SET location_id = s.location_id
        FROM #{source_table} s
        WHERE je.location_id IS NULL AND je.source_record_type = '#{type}'
          AND je.source_record_id = s.id AND s.location_id IS NOT NULL
      SQL
    end
  end

  def down
    # Nothing to undo: the columns themselves are dropped by the previous
    # migration's rollback.
  end
end
