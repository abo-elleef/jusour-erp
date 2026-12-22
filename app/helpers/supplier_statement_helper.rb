# frozen_string_literal: true

# A supplier statement row points back at whatever moved the AP balance: an
# invoice, a credit note, a voucher, a legacy invoice payment, or a manual
# journal entry. Each names itself and lives somewhere different, so the
# statement asks here rather than assuming.
module SupplierStatementHelper
  def supplier_statement_reference(source)
    case source
    when VendorInvoice        then [source.invoice_number, admin_inventory_vendor_invoice_path(source)]
    when VendorCreditNote     then [source.credit_note_number, admin_inventory_vendor_credit_note_path(source)]
    when Voucher              then [source.number, admin_accounting_voucher_path(source)]
    when VendorInvoicePayment then [source.vendor_invoice.invoice_number, admin_inventory_vendor_invoice_path(source.vendor_invoice)]
    when JournalEntry         then [source.entry_number, admin_accounting_journal_entry_path(source)]
    end
  end

  def supplier_statement_kind_label(kind)
    t("inventory.suppliers.statement.kinds.#{kind}", default: kind.to_s.humanize)
  end

  # A supplier balance as the accountant reads it, debit minus credit: negative
  # is what we owe them, positive is money paid ahead. Takes the stored balance
  # (positive = we owe), which every calculation keeps using; only what is shown
  # is flipped. ltr keeps the minus sign on the left of the number in Arabic.
  def supplier_balance(cents)
    tag.bdi(format_amount(-cents.to_i), dir: "ltr")
  end

  # The same inside a translated sentence, where invisible marks do ltr's job.
  def supplier_balance_text(cents)
    "\u2066#{format_amount(-cents.to_i)}\u2069"
  end

  # Any treasury's balance: a supplier's payable reads as supplier_balance, the
  # rest as the block formats them (format_amount when none is given).
  def treasury_balance(treasury_type, cents)
    return supplier_balance(cents) if treasury_type == "supplier_ap"

    block_given? ? yield(cents) : format_amount(cents)
  end
end
