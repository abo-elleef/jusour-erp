# frozen_string_literal: true

# Labels and links for the customer statement of account (customer page
# Statement tab and its printable page). Mirrors SupplierStatementHelper.
module CustomerStatementHelper
  # [label, path] for the document behind a statement row, or nil.
  def customer_statement_reference(source)
    case source
    when CustomerInvoice then [source.invoice_number, admin_sales_customer_invoice_path(source)]
    when CreditNote      then [source.credit_note_number, admin_sales_credit_note_path(source)]
    when Voucher         then [source.number, admin_accounting_voucher_path(source)]
    when JournalEntry    then [source.entry_number, admin_accounting_journal_entry_path(source)]
    end
  end

  def customer_statement_kind_label(kind)
    t("sales.statements.account.kinds.#{kind}", default: kind.to_s.humanize)
  end
end
