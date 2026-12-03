# frozen_string_literal: true

module Accounting
  # Points the accountant at the payroll rows worth a second look before
  # payday. Each row gets a list of flags; none means nothing stood out.
  #
  #   red   — probably wrong until someone checks it
  #   amber — unusual, probably right, but look
  #
  # Flags only describe; they never block recording or paying.
  class PayrollReviewFlags
    Flag = Struct.new(:key, :severity, :args, keyword_init: true) do
      def red?
        severity == :red
      end
    end

    # Net salary moving this much against last month is worth a look.
    BIG_CHANGE_RATIO = 0.25

    SEVERITY_ORDER = { red: 0, amber: 1 }.freeze

    # rows: MonthlyPayrollService::Result list for one month.
    # Returns { user_id => [Flag, ...] }, red flags first; rows with no flags
    # are left out.
    def self.for_rows(rows, payroll_month)
      new(rows, payroll_month).call
    end

    def initialize(rows, payroll_month)
      @rows = rows
      @payroll_month = payroll_month.to_date.beginning_of_month
    end

    def call
      previous = PayrollSnapshot.for_month(@payroll_month.prev_month)
                                .where(user_id: @rows.map { |r| r.user.id })
                                .index_by(&:user_id)

      @rows.each_with_object({}) do |row, result|
        flags = [
          no_attendance(row),
          changed_after_recording(row),
          paid_more_than_earned(row),
          big_change(row, previous[row.user.id])
        ].compact
        next if flags.empty?

        result[row.user.id] = flags.sort_by { |f| SEVERITY_ORDER.fetch(f.severity) }
      end
    end

    private

    # Paid from attendance but no day marked: the month falls back to the full
    # salary, which is right only if nobody forgot the attendance grid.
    def no_attendance(row)
      return unless row.user.attendance_paid?
      return if row.attendance_recorded

      Flag.new(key: :no_attendance, severity: :red, args: {})
    end

    # Recorded, but attendance, penalties, bonuses, advances or staff meals
    # changed since. Compares inputs only, not salary-derived amounts, so a
    # later raise doesn't flag every old month.
    def changed_after_recording(row)
      return unless row.finalized && row.snapshot && row.calculated

      snapshot = row.snapshot
      live = row.calculated
      changed = []
      changed << :attendance if %i[payable_days bonus_days penalty_days].any? { |f| snapshot.public_send(f).to_d != live.public_send(f).to_d }
      changed << :penalties if snapshot.penalties_cents.to_i != live.penalties_cents.to_i
      changed << :bonuses if snapshot.bonuses_cents.to_i != live.bonuses_cents.to_i
      changed << :advances if snapshot.advances_cents.to_i != advances_excluding_payout(live, snapshot)
      changed << :staff_meals if snapshot.staff_meals_cents.to_i != live.staff_meals_cents.to_i
      return if changed.empty?

      Flag.new(key: :changed_after_recording, severity: :red, args: { parts: changed })
    end

    # The month's own payout voucher is counted in live payments; the snapshot
    # recorded only what was paid before it.
    def advances_excluding_payout(live, snapshot)
      live.payments.reject { |v| snapshot.payout_voucher_id && v.id == snapshot.payout_voucher_id }
          .sum(&:signed_amount_cents) * -1
    end

    # Advances and staff meals during the month came to more than the month
    # earned: the employee ends the month owing the company.
    def paid_more_than_earned(row)
      month_payments = if row.finalized && row.snapshot
                         row.snapshot.advances_cents.to_i + row.snapshot.staff_meals_cents.to_i
                       else
                         row.paid_cents.to_i + row.staff_meals_cents.to_i
                       end
      earned = [row.net_pay_cents.to_i, 0].max
      return unless month_payments.positive? && month_payments > earned

      Flag.new(key: :paid_more_than_earned, severity: :red,
               args: { paid_cents: month_payments, earned_cents: earned })
    end

    def big_change(row, previous_snapshot)
      return unless previous_snapshot

      before = previous_snapshot.net_pay_cents.to_i
      now = row.net_pay_cents.to_i
      return unless before.positive? && now.positive?

      ratio = (now - before).to_d / before
      return if ratio.abs < BIG_CHANGE_RATIO

      Flag.new(key: :big_change, severity: :amber,
               args: { percent: (ratio * 100).round, previous_cents: before,
                       previous_month: @payroll_month.prev_month })
    end
  end
end
