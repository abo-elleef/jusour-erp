# frozen_string_literal: true

# One token per opened "new invoice" form, so the same form sent twice (double
# tap, network retry) can only ever save one invoice. Null on invoices that
# did not come from the form, and on everything saved before this.
class AddSubmissionTokenToCustomerInvoices < ActiveRecord::Migration[7.1]
  def change
    add_column :customer_invoices, :submission_token, :uuid
    add_index :customer_invoices, %i[company_id submission_token], unique: true,
      where: "submission_token IS NOT NULL"
  end
end
