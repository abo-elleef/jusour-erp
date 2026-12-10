# frozen_string_literal: true

module Accounting
  # Everything MonthlyPayrollService reads from the database for one month,
  # loaded for many staff at once: one grouped query per figure instead of
  # about eleven per employee. Pages listing every employee (the payroll page,
  # the staff payments report) pass it in; a single employee needs none.
  #
  # Each figure uses the same scopes as the per-employee code in
  # MonthlyPayrollService / User / AttendanceMonthService, only grouped, and
  # must give the same numbers. Staff not in +users+ aren't covered
  # (covers?), and the service then queries for them as before.
  class MonthlyPayrollPrefetch
    def initialize(users, payroll_month)
      @users = users.to_a
      @month = payroll_month.to_date.beginning_of_month
      @user_ids = @users.map(&:id).to_set
    end

    def covers?(user) = @user_ids.include?(user.id)

    # PayrollSnapshot.find_by(user:, payroll_month:)
    def snapshot(user) = snapshots[user.id]

    # adjustments.penalties / .bonuses .sum(:amount_cents)
    def penalties_cents(user) = adjustment_sums[[user.id, "penalty"]].to_i
    def bonuses_cents(user) = adjustment_sums[[user.id, "bonus"]].to_i

    # staff_meals_for_month
    def staff_meals_cents(user) = meal_sums[[user.id, user.company_id]].to_i

    # user.staff_vouchers_for_month(month).sum(&:signed_amount_cents):
    # receipts count plus, everything else minus (Voucher#signed_amount_cents).
    def vouchers_signed_cents(user)
      voucher_sums.sum do |(party_id, direction), cents|
        next 0 unless party_id == user.id

        direction == Voucher::RECEIPT ? cents.to_i : -cents.to_i
      end
    end

    # user.staff_manual_entries_cents_for_month(month)
    def manual_entries_cents(user)
      debit, credit = manual_entry_sums[[user.company_id, user.wages_account_code]]
      debit.to_i - credit.to_i
    end

    # user.staff_month_end_balance_cents(month)
    def month_end_balance_cents(user)
      debit, credit = balance_sums[[user.company_id, user.wages_account_code]]
      (credit.to_i - debit.to_i) + late_payout_cents[user.id].to_i
    end

    # The month's recorded attendance rows, for AttendanceMonthService.
    def attendance_records(user) = attendance_by_user[user.id] || []

    private

    def ids = @user_ids.to_a

    def snapshots
      @snapshots ||= PayrollSnapshot.where(user_id: ids, payroll_month: @month).index_by(&:user_id)
    end

    def adjustment_sums
      @adjustment_sums ||= PayrollAdjustment.where(user_id: ids).for_month(@month)
                                            .where(kind: %w[penalty bonus])
                                            .group(:user_id, :kind).sum(:amount_cents)
    end

    def meal_sums
      month_start = @month.beginning_of_month.beginning_of_day
      month_end   = @month.end_of_month.end_of_day
      @meal_sums ||= Payment
        .joins(:order)
        .where(payment_method: "staff_deduction", status: "completed")
        .where(orders: { staff_meal_user_id: ids })
        .where(created_at: month_start..month_end)
        .group("orders.staff_meal_user_id", "orders.company_id")
        .sum(:amount_cents)
    end

    def voucher_sums
      @voucher_sums ||= Voucher.for_staff_month(@month).where(party_id: ids)
                               .group(:party_id, :direction).sum(:amount_cents)
    end

    def staff_lines
      JournalEntryLine.joins(:journal_entry)
                      .where(journal_entries: { company_id: @users.map(&:company_id).uniq })
                      .where(account_code: @users.map(&:wages_account_code).uniq)
                      .group("journal_entries.company_id", "journal_entry_lines.account_code")
    end

    def sums_by_account(scope)
      scope.pluck(Arel.sql("journal_entries.company_id"), Arel.sql("journal_entry_lines.account_code"),
                  Arel.sql("SUM(journal_entry_lines.debit_cents)"), Arel.sql("SUM(journal_entry_lines.credit_cents)"))
           .to_h { |company_id, code, debit, credit| [[company_id, code], [debit, credit]] }
    end

    def manual_entry_sums
      @manual_entry_sums ||= sums_by_account(
        staff_lines.where(journal_entries: { source_record_type: nil, date: @month..@month.end_of_month })
      )
    end

    def balance_sums
      @balance_sums ||= sums_by_account(staff_lines.where(journal_entries: { date: ..@month.end_of_month }))
    end

    # This month's salary payout when it went out after the month ended.
    def late_payout_cents
      @late_payout_cents ||= begin
        users_by_voucher = Hash.new { |h, k| h[k] = [] }
        PayrollSnapshot.paid_late.for_month(@month).where(user_id: ids)
                       .pluck(:payout_voucher_id, :user_id).each { |voucher_id, user_id| users_by_voucher[voucher_id] << user_id }
        Voucher.active.where(id: users_by_voucher.keys).each_with_object(Hash.new(0)) do |voucher, out|
          users_by_voucher[voucher.id].uniq.each { |user_id| out[user_id] += voucher.signed_amount_cents }
        end
      end
    end

    def attendance_by_user
      @attendance_by_user ||= StaffAttendance.where(user_id: ids).for_month(@month).recorded
                                             .includes(:attendance_status).group_by(&:user_id)
    end
  end
end
