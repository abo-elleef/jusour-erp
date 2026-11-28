# frozen_string_literal: true

# The noon email about yesterday's business day (see Accounting::DaySummaryJob).
# The caller sets the tenant, time zone and locale; the result is an
# Accounting::DaySummaryService result already limited to the reader's branches.
#
# The email is a summary, not a report: every section links to the page that
# has the detail, filtered to the same day.
class DaySummaryMailer < ApplicationMailer
  helper :application

  def daily(user, result, limited: false)
    @user = user
    @company = user.company
    @result = result
    @limited = limited
    date = result.date
    day = { start_date: date.iso8601, end_date: date.iso8601 }
    @links = {
      sales: admin_accounting_sales_reports_url(**day),
      open_orders: admin_accounting_sales_reports_url(**day, include_open: "1"),
      drawers: admin_accounting_cash_drawer_index_url(date: date.iso8601),
      cashiers: admin_accounting_sales_performance_index_url(**day, tab: "cashier"),
      branches: admin_accounting_sales_performance_index_url(**day, tab: "branch"),
      exceptions: admin_accounting_sales_performance_index_url(**day, tab: "exceptions"),
      trends: admin_accounting_menu_trends_url
    }
    @drawer_url = ->(session) { admin_accounting_cash_drawer_url(session) }
    @opt_out_url = opt_out_url(user, "day-summary")

    mail(to: user.email,
         subject: t("day_summary_mailer.daily.subject", company: @company.name, day: l(date, format: :long),
                                                        sales: view_context.format_money(result.today.net_cents)))
  end
end
