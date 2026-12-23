# frozen_string_literal: true

# The Expenses and Incomes lists: the Unpaid tab and the sorting they share.
#
# The Unpaid tab shows everything still open up to the end date, whatever the
# start date. Closing a month means finding what earlier months left open, and
# the usual "this month" range would hide exactly those. It shows what was owed on
# the end date, so a payment made since does not change a month already closed.
module PaymentStatusList
  extend ActiveSupport::Concern

  UNPAID = "unpaid"
  MATCH = "match"
  SORTS = %w[date amount outstanding].freeze

  private

  # Sets @unpaid_tab, @unpaid_count and @outstanding_cents, and returns the rows
  # of the open tab. `scope` carries every filter except the dates.
  def narrow_to_payment_tab(scope)
    @match_tab = params[:tab] == MATCH
    @unpaid_tab = params[:status] == UNPAID && !@match_tab
    open = scope.as_of(@end_date).unpaid.on_date_range(nil, @end_date)
    @unpaid_count = open.unscope(:includes).count
    return scope.on_date_range(@start_date, @end_date) unless @unpaid_tab

    @outstanding_cents = open.unscope(:includes).sum(:outstanding_cents).to_i
    open.preload(:party)
  end

  # Its own tab. The account behind the list belongs to the whole company, so the
  # tab ignores every filter but the end date.
  def reconcile_with_ledger(movements)
    return unless @match_tab

    @reconciliation = ::Accounting::UnpaidReconciliationService.new(movements, as_of: @end_date)
  end

  def flag_voided_vouchers(rows)
    ids = rows.select(&:nothing_paid?).map(&:id)
    @voided_voucher_ids = ids.empty? ? [] : rows.first.class.record_class.with_voided_voucher(ids).pluck(:id)
  end

  def days_open(record)
    helpers.movement_days_open(record, @end_date) if record.outstanding_cents.positive?
  end

  # Newest first, except the Unpaid tab: what has waited longest comes first.
  def sort_movements(scope)
    @sort = SORTS.include?(params[:sort]) ? params[:sort] : "date"
    @direction = %w[asc desc].include?(params[:dir]) ? params[:dir] : (@unpaid_tab ? "asc" : "desc")
    column = { "date" => scope.klass.date_column, "amount" => :amount_cents,
               "outstanding" => :outstanding_cents }.fetch(@sort)
    scope.order(Arel.sql("#{scope.klass.table_name}.#{column} #{@direction}"), created_at: @direction.to_sym)
  end

  def payment_status_label(record)
    record.payment_status ? helpers.movement_status_label(record) : nil
  end
end
