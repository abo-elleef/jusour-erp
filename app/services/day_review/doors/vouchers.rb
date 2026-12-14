# frozen_string_literal: true

module DayReview
  module Doors
    # Receipt and payment vouchers dated this day. Totals count every
    # non-voided voucher, backfilled ones included, exactly as the Vouchers
    # page footer does: a backfilled voucher documents cash that really moved
    # that day (it just posts nothing itself). Vouchers belong to the company,
    # not a branch, so the branch filter does not narrow them.
    class Vouchers < Door
      door key: "vouchers", permission: "accounting:transactions"

      FILTERS = %w[all receipts payments voided back_dated].freeze
      SORTS = { "time" => "vouchers.created_at", "amount" => "vouchers.amount_cents" }.freeze

      def figures
        cash = dated.active
        [
          figure(:received, cash.receipts.sum(:amount_cents).to_i, :money),
          figure(:paid, cash.payments.sum(:amount_cents).to_i, :money),
          figure(:vouchers, dated.active.count)
        ]
      end

      def flags
        voided = rows(filter: "voided")
        late = rows(filter: "back_dated")
        [
          flag(:voided_vouchers, voided.count, cents: voided.sum(:amount_cents).to_i, filter: "voided"),
          flag(:back_dated_vouchers, late.count, cents: late.sum(:amount_cents).to_i, filter: "back_dated")
        ].select { |f| f.count.positive? }
      end

      def filters = FILTERS

      def rows(filter:, sort: nil, direction: nil)
        scope = case filter
                when "receipts" then dated.receipts
                when "payments" then dated.payments
                # Voided during this day, whatever date the voucher carries.
                when "voided" then Voucher.voided.where(voided_at: entered_window)
                # Backfilled vouchers are the system documenting old cash, not a
                # person dating something into the past.
                when "back_dated" then back_dated(Voucher.posting, :voucher_date, "vouchers.created_at")
                else dated
                end
        dir = direction == "asc" ? "ASC" : "DESC"
        scope.preload(:treasury, :user, :party)
             .reorder(Arel.sql("#{SORTS.fetch(sort, SORTS['time'])} #{dir}"), Arel.sql("vouchers.id"))
      end

      def totals(filter:)
        scope = rows(filter: filter).unscope(:preload)
        # The voided list totals what was voided; every other list totals cash.
        scope = scope.active unless filter == "voided"
        { received_cents: scope.receipts.sum(:amount_cents).to_i, paid_cents: scope.payments.sum(:amount_cents).to_i }
      end

      private

      def dated = Voucher.where(voucher_date: date)
    end
  end
end
