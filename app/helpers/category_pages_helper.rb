# frozen_string_literal: true

# Expense and income categories share their pages; these give each side its own
# paths, and one look for a change between two periods.
module CategoryPagesHelper
  def category_page_path(category, **params)
    category.is_a?(ExpenseCategory) ? admin_accounting_expense_category_path(category, params) : admin_accounting_income_category_path(category, params)
  end

  def edit_category_page_path(category)
    category.is_a?(ExpenseCategory) ? edit_admin_accounting_expense_category_path(category) : edit_admin_accounting_income_category_path(category)
  end

  def categories_index_path(side, **params)
    side.expense? ? admin_accounting_expense_categories_path(params) : admin_accounting_income_categories_path(params)
  end

  def merge_categories_path(side, **params)
    side.expense? ? merge_admin_accounting_expense_categories_path(params) : merge_admin_accounting_income_categories_path(params)
  end

  # The expenses or incomes list narrowed to exactly what a figure adds up. The
  # range is marked as passing, so opening it does not change the one the
  # reports share.
  def category_entries_path(side, category, range, location_id: nil, **params)
    params = params.merge(category_id: category.id, start_date: range.first, end_date: range.last,
                          transient_range: 1, location_id: location_id.presence).compact
    side.expense? ? admin_accounting_expenses_path(params) : admin_accounting_incomes_path(params)
  end

  # A category's name, opening its page for those who may see its figures.
  def category_name_link(category)
    return if category.nil?
    return category.name unless current_user.can?("accounting:setup") && current_user.can?("accounting:transactions")

    link_to category.name, category_page_path(category), class: "text-amber-700 hover:text-amber-800"
  end

  def category_type_label(category)
    category.is_a?(ExpenseCategory) ? accounting_expense_category_type(category.category_type) : accounting_income_category_type(category.category_type)
  end

  # "+1,200 (+15%)". Spending more is red, earning more is green.
  def category_change(side, change_cents, change_pct)
    return tag.span("—", class: "text-gray-300") if change_cents.zero?

    good = side.expense? ? change_cents.negative? : change_cents.positive?
    sign = change_cents.positive? ? "+" : ""
    # Next to almost nothing before, a percentage says nothing.
    pct = change_pct && change_pct.abs < 1000 && tag.span("(#{sign}#{number_with_precision(change_pct, precision: 0)}%)", class: "text-xs")
    tag.span(safe_join([tag.bdi("#{sign}#{format_amount(change_cents)}", dir: "ltr"), (tag.bdi(pct, dir: "ltr") if pct)].compact, " "),
             class: "whitespace-nowrap #{good ? 'text-green-700' : 'text-red-700'}")
  end

  def category_range_label(range)
    # The dash stays on the first date's line when the two do not fit on one.
    first = tag.span(safe_join([date_with_day(range.first, format: :long), " –"]), class: "whitespace-nowrap")
    safe_join([first, date_with_day(range.last, format: :long)], " ")
  end

  def merge_location_options
    Location.ordered.map { |l| [l.active? ? l.name : "#{l.name} (#{t('accounting.shared.inactive_branch')})", l.id] }
  end

  def compare_period_options(selected)
    options_for_select(Accounting::ComparePeriod::MODES.map { |mode| [t("accounting.category_pages.compare.#{mode}"), mode] }, selected)
  end
end
