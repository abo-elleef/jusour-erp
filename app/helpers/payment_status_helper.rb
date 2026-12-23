# frozen_string_literal: true

# Paid, partly paid or unpaid, on the Expenses and Incomes lists.
module PaymentStatusHelper
  PAYMENT_STATUS_TONES = {
    paid: "bg-green-50 text-green-800 border-green-200",
    partly_paid: "bg-amber-50 text-amber-800 border-amber-200",
    unpaid: "bg-red-50 text-red-800 border-red-200"
  }.freeze

  def movement_status_label(movement)
    side = movement.is_a?(ExpenseMovement) ? "expenses" : "incomes"
    t("accounting.#{side}.payment_status.#{movement.payment_status}")
  end

  def movement_status_badge(movement)
    return if movement.payment_status.nil?

    tag.span(movement_status_label(movement),
             class: "inline-block whitespace-nowrap text-xs font-semibold px-2 py-0.5 rounded-md border " \
                    "#{PAYMENT_STATUS_TONES.fetch(movement.payment_status)}")
  end

  # Never counted past today, for a month that has not ended.
  def movement_days_open(movement, as_of)
    ([as_of, Date.current].min - movement.public_send(movement.class.date_column)).to_i.clamp(0..)
  end

  # The voucher form, ready to pay (or collect) what is left on this record.
  def settle_movement_path(movement)
    record = movement.class.record_class
    new_admin_accounting_voucher_path(
      direction: record == Expense ? Voucher::PAYMENT : Voucher::RECEIPT,
      settles: "#{record.name}:#{movement.id}"
    )
  end
end
