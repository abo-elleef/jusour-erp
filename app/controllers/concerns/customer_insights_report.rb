# frozen_string_literal: true

# The Client insights report (Sales::CustomerInsightsService), shared by the
# distribution page (Admin::Sales, invoices) and the restaurant page
# (Admin::Accounting, orders). The including controller defines
# #build_insights_service and #insights_path(params).
#
# The monthly table is computed on the page itself; every other section is a
# lazy Turbo Frame (?section=...), and the clients behind a number of the
# monthly table load into a frame under it (?section=members&kind=&month=), so
# clicking a number keeps the reader where they were.
module CustomerInsightsReport
  extend ActiveSupport::Concern

  SECTIONS = %w[cohorts at_risk top new_clients members].freeze
  DEFAULT_MONTHS = 12
  VIEWS = "admin/sales/customer_insights"

  included do
    helper_method :insights_path
  end

  def index
    @end_month = parse_month(params[:end_month]) || Date.current.beginning_of_month
    @start_month = parse_month(params[:start_month]) || @end_month.advance(months: -(DEFAULT_MONTHS - 1))
    @start_month, @end_month = @end_month, @start_month if @start_month > @end_month

    @service = build_insights_service
    @restaurant = @service.orders?

    if SECTIONS.include?(params[:section])
      render_section(params[:section])
    else
      @rows = @service.monthly
      @totals = @service.monthly_totals
      render "#{VIEWS}/index"
    end
  end

  private

  def render_section(section)
    case section
    when "cohorts" then render partial: "#{VIEWS}/cohorts_section", locals: { rows: @service.cohorts }
    when "at_risk"
      lost_after = params[:lost_after].to_i
      lost_after = @service.default_lost_after unless @service.lost_after_choices.include?(lost_after)
      within = params[:within].to_i
      within = @service.default_within unless @service.within_choices.include?(within)
      render partial: "#{VIEWS}/at_risk_section",
        locals: { rows: @service.at_risk(lost_after: lost_after, within: within), lost_after: lost_after, within: within }
    when "top" then render partial: "#{VIEWS}/top_section", locals: { data: @service.concentration }
    when "new_clients" then render partial: "#{VIEWS}/new_clients_section", locals: { data: @service.new_client_breakdowns }
    when "members"
      kind = params[:kind] if ::Sales::CustomerInsightsService::KINDS.include?(params[:kind])
      month = parse_month(params[:month])
      return head(:bad_request) unless kind && month

      render partial: "#{VIEWS}/members_section", locals: { kind: kind, month: month, rows: @service.members(kind, month) }
    end
  end

  # "2026-05" (what <input type="month"> sends) → 2026-05-01.
  def parse_month(value)
    return unless value.to_s.match?(/\A\d{4}-\d{2}\z/)

    Date.strptime(value, "%Y-%m")
  rescue Date::Error
    nil
  end
end
