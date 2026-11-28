# frozen_string_literal: true

# The weekly Menu trends email to a company's owners (see
# Accounting::MenuTrendsDigestJob). The caller sets the tenant, time zone and
# locale; the result is the same Accounting::MenuItemTrendsService result the
# report page shows, so the email and the page always agree.
class MenuTrendsMailer < ApplicationMailer
  ROWS_PER_SECTION = 5
  SECTIONS = %w[rising declining stopped new].freeze

  def weekly_digest(user, result)
    @user = user
    @company = user.company
    @result = result
    @sections = SECTIONS.to_h { |bucket| [bucket, result.rows.select { |r| r.bucket == bucket }.first(ROWS_PER_SECTION)] }
    @no_sales = result.rows.select { |r| r.bucket == "no_sales" }
    @top_sellers = result.rows.select { |r| r.units.positive? }.first(ROWS_PER_SECTION)
    @report_url = admin_accounting_menu_trends_url
    @opt_out_url = opt_out_url(user, "menu-trends")

    range = result.current_range
    mail(to: user.email,
         subject: t("menu_trends_mailer.weekly_digest.subject", company: @company.name,
                                                                 from: l(range.first, format: :day_month), to: l(range.last, format: :day_month)))
  end
end
