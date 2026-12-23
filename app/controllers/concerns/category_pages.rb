# frozen_string_literal: true

# The list, the page and the merge of accounting categories. Expense and income
# categories share all three; the including controller says which side it is
# (#category_side) and keeps its own form actions.
#
# The figures are the expenses and incomes themselves, so they need the
# permission of those lists; without it the list shows only the names.
module CategoryPages
  extend ActiveSupport::Concern

  SORTS = {
    "name" => ->(row) { row.category.name.downcase },
    "type" => ->(row) { [row.category.category_type, row.category.name.downcase] },
    "count" => :count.to_proc,
    "total" => :cents.to_proc,
    "previous" => :previous_cents.to_proc,
    "change" => :change_cents.to_proc
  }.freeze
  TABS = %w[overview entries history].freeze
  ENTRY_SORTS = { "date" => nil, "amount" => :amount_cents }.freeze

  included do
    include SessionDateRange

    helper_method :category_side, :figures_visible?, :can_merge_categories?
    before_action :authorize_figures!, only: :show
    before_action :authorize_merge!, only: %i[merge perform_merge]
  end

  # Not paged: a company has a few dozen categories, and the order they are
  # dragged into only means something on the whole list.
  def index
    load_period
    @q = category_side.category_class.ransack(name_filters)
    @filtered = name_filters.values.any?(&:present?)
    @rows = figures.rows(@q.result.ordered)
    @total = ::Accounting::CategoryFigures.total(@rows)
    @sort = params[:sort].presence_in(SORTS.keys)
    @direction = params[:dir] == "desc" ? "desc" : "asc"
    if @sort
      @rows = @rows.sort_by(&SORTS.fetch(@sort))
      @rows.reverse! if @direction == "desc"
    end
    @reorderable = !@filtered && @sort.nil?
  end

  def show
    load_period
    @tab = params[:tab].presence_in(TABS) || TABS.first
    @insights = ::Accounting::CategoryInsights.new(
      category: @category, range: @start_date..@end_date, compare_range: @compare.range, location_id: @location_id
    )
    load_entries if @tab == "entries"
    @audits = category_history if @tab == "history"
  end

  # Choose which category stays, what it is called and which branch each one's
  # records belong to. Everything picked so far travels in the query string, so
  # adding one more category loses nothing.
  def merge
    @categories = merge_categories
    @choices = category_side.category_class.manual.ordered.where.not(id: @categories.map(&:id))
    @keep = @categories.find { |category| category.id == params[:keep] } || @categories.max_by { |c| record_counts(c)[:all] }
    @name = params[:name].presence || @keep&.name
    @branches = @categories.to_h { |category| [category.id, chosen_branch(category)] }
    @counts = @categories.index_with { |category| record_counts(category) }
  end

  def perform_merge
    categories = merge_categories
    target = categories.find { |category| category.id == params[:keep] }
    moved = ::Accounting::MergeCategories.new(
      target: target, sources: categories - [target], by: current_user, name: params[:name],
      branches: submitted_branches
    ).call
    redirect_to({ action: :show, id: target.id }, notice: t("accounting.category_pages.merge.done", name: target.name, count: moved))
  rescue ::Accounting::MergeCategories::Error => e
    redirect_to({ action: :merge, ids: params[:ids], keep: params[:keep], name: params[:name],
                  branches: submitted_branches }, alert: e.message)
  end

  private

  # A typed address can carry q as plain text; only the form's fields count.
  def name_filters
    params[:q].respond_to?(:to_unsafe_h) ? params[:q].to_unsafe_h : {}
  end

  def figures_visible? = current_user.can?("accounting:transactions")

  def can_merge_categories?
    AccountingPolicy.new(current_user, category_side.category_class).destroy?
  end

  def authorize_figures!
    raise Pundit::NotAuthorizedError unless figures_visible?
  end

  def authorize_merge!
    raise Pundit::NotAuthorizedError unless can_merge_categories?
  end

  def load_period
    parse_date_range(default_start: Date.current.beginning_of_month)
    @start_date, @end_date = [@start_date, @end_date].minmax
    @location_id = params[:location_id].presence
    @compare = ::Accounting::ComparePeriod.new(
      start_date: @start_date, end_date: @end_date, mode: params[:compare],
      custom_start: safe_date_param(:compare_start), custom_end: safe_date_param(:compare_end)
    )
  end

  def figures
    ::Accounting::CategoryFigures.new(
      side: category_side, range: @start_date..@end_date, compare_range: @compare.range, location_id: @location_id
    )
  end

  def load_entries
    @sort = params[:sort].presence_in(ENTRY_SORTS.keys) || "date"
    @direction = params[:dir] == "asc" ? "asc" : "desc"
    column = ENTRY_SORTS[@sort] || category_side.date_column
    scope = @insights.entries.includes(:user, :treasury, :location, :voucher)
                     .order(column => @direction, created_at: @direction, id: @direction)
    @pagy, @entries = pagy(:offset, scope, limit: 50)
  end

  # Its own edits and the merges into it, newest first.
  def category_history
    merges = AuditLogEntry.where(record_type: @category.class.name, record_id: @category.id).includes(:user)
    (@category.audits.includes(:user).to_a + merges.to_a).sort_by(&:created_at).reverse
  end

  def merge_categories
    ids = Array(params[:ids]).grep(String).compact_blank
    category_side.category_class.manual.ordered.where(id: ids).to_a
  end

  def submitted_branches
    params[:branches].respond_to?(:permit!) ? params[:branches].to_unsafe_h.transform_values(&:to_s) : {}
  end

  # The branch already picked, or the one the category is named after.
  def chosen_branch(category)
    return submitted_branches[category.id] if submitted_branches.key?(category.id)

    name = plain_arabic(category.name)
    merge_locations.select { |location| name.include?(plain_arabic(location.name).delete_prefix("فرع ")) }
                   .max_by { |location| location.name.length }&.id
  end

  def merge_locations = @merge_locations ||= Location.ordered.to_a

  # Spellings people mix freely: المنصورة and المنصوره are one name.
  def plain_arabic(text) = text.downcase.squish.tr("ةأإآى", "هاااي")

  def record_counts(category)
    @record_counts ||= {}
    @record_counts[category.id] ||= begin
      side = category_side
      scopes = [side.record_class.where(side.category_key => category.id), Voucher.where(side.category_key => category.id)]
      { all: scopes.sum(&:count), without_branch: scopes.sum { |scope| scope.where(location_id: nil).count } }
    end
  end
end
