# frozen_string_literal: true

module SalesReportsHelper
  # A sortable <th> for the sales-reports tabs (see sortable_table_controller.js):
  # clicking it sorts the table body by the <td data-sort-key="key"> in each row.
  def sortable_report_th(label, key, type: :string, align: :end, pe: false)
    classes = +"p-3 cursor-pointer select-none hover:text-gray-700 transition-colors"
    classes << (align == :start ? " text-start ps-5" : " text-end")
    classes << " pe-5" if pe

    data = { sortable_table_target: "header", action: "click->sortable-table#sort", sort_key: key }
    data[:sort_type] = "number" if type == :number

    tag.th(class: classes, data: data) do
      safe_join([label, tag.span("", class: "inline-block w-3 text-[10px] align-middle", data: { sort_indicator: true })])
    end
  end

  # A <td> with a part's share of a whole as a bold % (e.g. a choice's units
  # out of its item's). Used by Sales & consumption and the menu item Sales tab.
  def share_pct_cell(part, whole, css: "p-3")
    pct = whole.to_f.positive? ? part * 100.0 / whole : 0
    tag.td("#{number_with_precision(pct, precision: 0)}%", class: "#{css} text-sm font-semibold tabular-nums text-gray-900")
  end
end
