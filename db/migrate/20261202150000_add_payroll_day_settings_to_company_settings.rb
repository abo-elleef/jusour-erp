# frozen_string_literal: true

# payroll_days_base: the daily rate is the monthly salary divided by this.
#   30 (default) keeps today's pay rule; any other value switches attendance
#   pay to "salary minus missing days" (Accounting::AttendanceMonthService).
# max_off_days_per_month: how many O (planned off) days one staff member may
#   have in a month on the attendance grid. 0 = no limit.
class AddPayrollDaySettingsToCompanySettings < ActiveRecord::Migration[7.1]
  def change
    add_column :company_settings, :payroll_days_base, :integer, default: 30, null: false
    add_column :company_settings, :max_off_days_per_month, :integer, default: 0, null: false
  end
end
