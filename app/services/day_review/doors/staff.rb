# frozen_string_literal: true

module DayReview
  module Doors
    # Money and records about staff on this day: vouchers to and from staff
    # accounts (payroll is paid by voucher), penalties and bonuses dated that
    # day, drawer shortages charged to a cashier, and attendance marks that cost
    # or earn pay. Staff belong to the company, so the branch filter does not
    # narrow this door.
    class Staff < Door
      door key: "staff", permission: "payroll:view"

      def figures
        cash = staff_vouchers.active
        list = [
          figure(:paid_to_staff, cash.payments.sum(:amount_cents).to_i, :money),
          figure(:received_from_staff, cash.receipts.sum(:amount_cents).to_i, :money),
          figure(:penalties, adjustments.where(kind: "penalty").sum(:amount_cents).to_i, :money),
          figure(:bonuses, adjustments.where(kind: "bonus").sum(:amount_cents).to_i, :money)
        ]
        list << figure(:attendance_marks, marked_attendance.count) if attendance?
        list
      end

      def flags
        shortages = shortage_vouchers
        late = back_dated_adjustments
        [
          flag(:staff_shortages, shortages.count, cents: shortages.sum(:amount_cents).to_i, filter: "shortages"),
          flag(:back_dated_adjustments, late.count, filter: "back_dated"),
          flag(:staff_vouchers_voided, Voucher.voided.where(party_type: "User", voided_at: entered_window).count, filter: "vouchers")
        ].select { |f| f.count.positive? }
      end

      def filters
        %w[vouchers adjustments shortages] + (attendance? ? %w[attendance] : []) + %w[back_dated]
      end

      def rows(filter:, sort: nil, direction: nil)
        dir = direction == "asc" ? :asc : :desc
        case filter
        when "adjustments", "back_dated"
          source = filter == "back_dated" ? back_dated_adjustments : adjustments
          source.preload(:user, :recorded_by).reorder((sort == "amount" ? :amount_cents : :created_at) => dir)
        when "shortages"
          shortage_vouchers.preload(:treasury, :user, :party).reorder(created_at: dir)
        when "attendance"
          marked_attendance.preload(:user, :attendance_status, :recorded_by).reorder(created_at: dir)
        else
          # Voided today shows here too (struck through), whatever its date.
          scope = staff_vouchers.or(Voucher.voided.where(party_type: "User", voided_at: entered_window))
          scope.preload(:treasury, :user, :party).reorder((sort == "amount" ? :amount_cents : :created_at) => dir)
        end
      end

      def totals(filter:)
        case filter
        when "adjustments", "back_dated"
          source = filter == "back_dated" ? back_dated_adjustments : adjustments
          { penalty_cents: source.where(kind: "penalty").sum(:amount_cents).to_i,
            bonus_cents: source.where(kind: "bonus").sum(:amount_cents).to_i }
        when "shortages" then { paid_cents: shortage_vouchers.sum(:amount_cents).to_i, received_cents: 0 }
        when "attendance" then {}
        else
          cash = staff_vouchers.active
          { paid_cents: cash.payments.sum(:amount_cents).to_i, received_cents: cash.receipts.sum(:amount_cents).to_i }
        end
      end

      private

      def attendance? = Current.company&.feature_enabled?(:attendance)

      def staff_vouchers = Voucher.where(party_type: "User", voucher_date: date)

      # A short drawer is put on the cashier's staff account by a payment voucher.
      def shortage_vouchers = staff_vouchers.active.where(purpose: Voucher::CASH_SHORTAGE)

      def adjustments = PayrollAdjustment.where(happened_at: date)

      # Penalties and bonuses typed during this day for another day.
      def back_dated_adjustments = back_dated(PayrollAdjustment.all, :happened_at, "payroll_adjustments.created_at")

      # Marks that cost pay (absence, part day) or earn it (bonus days); an
      # ordinary full paid day, or the weekly day off, is not news.
      def marked_attendance
        StaffAttendance.where(date: date).joins(:attendance_status)
          .where.not(attendance_statuses: { code: AttendanceStatus::OFF_CODE })
          .where("attendance_statuses.paid_fraction < 1 OR attendance_statuses.penalty_days > 0 OR attendance_statuses.bonus_days > 0")
      end
    end
  end
end
