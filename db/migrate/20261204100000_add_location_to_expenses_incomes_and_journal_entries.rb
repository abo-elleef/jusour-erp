# frozen_string_literal: true

# A branch (or warehouse) an expense or income belongs to. Empty means the
# whole company, which stays the default.
#
# The branch is also stored on the journal entry, because every P&L figure is
# read from the ledger: a branch kept only on the Expense row would give a
# "P&L by branch" that leaves out purchases, payroll and manual entries, and no
# longer adds up to the company P&L.
class AddLocationToExpensesIncomesAndJournalEntries < ActiveRecord::Migration[7.1]
  def change
    add_reference :expenses,        :location, type: :uuid, foreign_key: true, null: true
    add_reference :incomes,         :location, type: :uuid, foreign_key: true, null: true
    add_reference :journal_entries, :location, type: :uuid, foreign_key: true, null: true

    add_column :expense_categories, :requires_location, :boolean, default: false, null: false
    add_column :income_categories,  :requires_location, :boolean, default: false, null: false
  end
end
