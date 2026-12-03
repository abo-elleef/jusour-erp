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
    # Bonuses or penalties above this share of the base salary.
    LARGE_BONUS_RATIO = 0.2
    LARGE_PENALTY_RATIO = 0.2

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
          missing_salary(row),
          zero_pay(row),
          changed_after_recording(row),
          paid_more_than_earned(row),
          attendance_above_base(row),
          big_change(row, previous[row.user.id]),
          large_bonus(row),
          bonus_without_note(row),
          large_penalties(row),
          penalties_waived(row),
          joined_this_month(row),
          left_this_month(row),
          old_debt(row)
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
      # Only more paid than recorded: money handed out after the figures were
      # locked. Less would mostly be months recorded under the old advances
      # table (before advances became vouchers), where the live side reads 0.
      changed << :advances if advances_excluding_payout(live, snapshot) > snapshot.advances_cents.to_i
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

    # No base salary at all, or an attendance-paid employee with no daily
    # rate: pay can only come out wrong.
    def missing_salary(row)
      no_salary = row.base_salary_cents.to_i <= 0
      no_rate = row.user.attendance_paid? && row.daily_rate_cents.to_i <= 0
      return unless no_salary || no_rate

      Flag.new(key: :missing_salary, severity: :red, args: {})
    end

    # Worked days but the month pays nothing (penalties ate it, or the rate
    # is missing). Advances are a separate flag; this looks at earnings.
    def zero_pay(row)
      return unless row.attendance_recorded && row.payable_days.to_d.positive?
      return if row.net_pay_cents.to_i.positive?
      return if missing_salary(row) # already says why

      Flag.new(key: :zero_pay, severity: :red, args: { days: row.payable_days.to_d })
    end

    # Extra or bonus days took attendance pay over the full monthly salary.
    def attendance_above_base(row)
      return unless row.attendance_recorded
      return unless row.base_salary_cents.to_i.positive?
      return unless row.attendance_pay_cents.to_i > row.base_salary_cents.to_i

      Flag.new(key: :attendance_above_base, severity: :amber,
               args: { above_cents: row.attendance_pay_cents.to_i - row.base_salary_cents.to_i })
    end

    def large_bonus(row)
      return unless large?(row.bonuses_cents, row.base_salary_cents, LARGE_BONUS_RATIO)

      Flag.new(key: :large_bonus, severity: :amber,
               args: { percent: percent_of(row.bonuses_cents, row.base_salary_cents) })
    end

    # A bonus with nothing written on it: nobody can tell later why it was given.
    def bonus_without_note(row)
      count = adjustments(row).count { |a| a.kind == "bonus" && a.notes.blank? }
      return unless count.positive?

      Flag.new(key: :bonus_without_note, severity: :amber, args: { count: count })
    end

    def large_penalties(row)
      return unless large?(row.penalties_cents, row.base_salary_cents, LARGE_PENALTY_RATIO)

      Flag.new(key: :large_penalties, severity: :amber,
               args: { percent: percent_of(row.penalties_cents, row.base_salary_cents) })
    end

    # Penalties would have pushed the month below zero, so the cap waived part.
    def penalties_waived(row)
      return unless row.penalties_waived_cents.to_i.positive?

      Flag.new(key: :penalties_waived, severity: :amber, args: { amount_cents: row.penalties_waived_cents.to_i })
    end

    def joined_this_month(row)
      date = row.user.employment_start_on
      # Starting on the 1st is a full month, not a partial one.
      return unless date && date > @payroll_month && month_range.cover?(date)

      Flag.new(key: :joined_this_month, severity: :amber, args: { date: date })
    end

    # The final settlement month.
    def left_this_month(row)
      date = row.user.employment_end_on
      return unless date && month_range.cover?(date)

      Flag.new(key: :left_this_month, severity: :amber, args: { date: date })
    end

    # Owed the company before this month began. It isn't taken from this
    # month's pay (repaid by receipt voucher), but worth knowing before cash
    # changes hands.
    def old_debt(row)
      balance = row.user.staff_month_end_balance_cents(@payroll_month.prev_month)
      return unless balance.negative?

      Flag.new(key: :old_debt, severity: :amber, args: { amount_cents: -balance })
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

    def month_range
      @payroll_month..@payroll_month.end_of_month
    end

    def adjustments(row)
      (row.calculated || row).adjustments.to_a
    end

    def large?(cents, base_cents, ratio)
      base_cents.to_i.positive? && cents.to_i > base_cents.to_i * ratio
    end

    def percent_of(cents, base_cents)
      (cents.to_i * 100.0 / base_cents.to_i).round
    end
  end
end
