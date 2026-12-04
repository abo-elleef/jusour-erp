# frozen_string_literal: true

# A paid-out: an expense paid in cash out of a cashier's drawer during a shift.
# A dedicated link rather than source_record, because the drawer's over/short
# re-sync destroys every expense it finds through source_record.
class AddCashDrawerSessionToExpenses < ActiveRecord::Migration[7.1]
  def change
    add_reference :expenses, :cash_drawer_session, type: :uuid, foreign_key: true, index: true
  end
end
