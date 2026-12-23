# frozen_string_literal: true

# The tabbed location form (admin/locations/_form): which tabs a location gets,
# which one opens first, and the label / switch rows its tabs are built from.
module LocationFormHelper
  LOCATION_FORM_TABS = %w[details cash register tables online].freeze
  # A central kitchen sells nothing, so it has no register, tables or menu.
  LOCATION_FORM_KITCHEN_TABS = %w[details cash].freeze

  LOCATION_FORM_ERROR_TABS = {
    "cash" => /\A(deposit_|cash_|food_cost_)/,
    "register" => /(_pin|_customer_mode)\z/,
    "tables" => /\Atable_(count|service)\z/,
    # The model's :base errors are all about the menu row and online ordering.
    "online" => /\A(base\z|online_)/
  }.freeze

  LOCATION_SWITCH_TRACK_CLASS =
    "relative block w-11 h-6 shrink-0 rounded-full bg-gray-300 transition-colors peer-checked:bg-amber-600 " \
    "peer-focus-visible:ring-2 peer-focus-visible:ring-amber-300 after:content-[''] after:absolute after:top-0.5 " \
    "after:start-0.5 after:h-5 after:w-5 after:rounded-full after:bg-white after:shadow after:transition-all " \
    "peer-checked:after:translate-x-5 rtl:peer-checked:after:-translate-x-5"

  def location_form_tabs(location)
    location.branch? ? LOCATION_FORM_TABS : LOCATION_FORM_KITCHEN_TABS
  end

  # After a refused save, the first tab with something to fix; otherwise the tab
  # the link asked for.
  def location_form_initial_tab(location, requested = nil)
    tabs = location_form_tabs(location)
    if location.errors.any?
      with_errors = location.errors.attribute_names.map { |name| location_form_error_tab(name) }
      return tabs.find { |tab| with_errors.include?(tab) } || tabs.first
    end

    tabs.include?(requested) ? requested : tabs.first
  end

  # The hint sits behind an "i" beside the label, never inside it: a click on
  # the icon would otherwise land on the field.
  def location_field_label(target, text, hint: nil)
    tag.div(class: "flex items-center mb-1.5") do
      label_tag(target, text, class: "text-xs font-semibold text-gray-600") +
        (hint ? info_tooltip_icon(hint) : "".html_safe)
    end
  end

  # One on/off setting: its name at the start of the row, the switch at the end.
  def location_switch_row(form, field, text, hint: nil)
    tag.div(class: "flex items-center justify-between gap-4 py-3") do
      name = tag.div(class: "flex items-center min-w-0") do
        form.label(field, text, class: "text-sm font-medium text-gray-900 cursor-pointer") +
          (hint ? info_tooltip_icon(hint) : "".html_safe)
      end
      switch = tag.label(class: "relative shrink-0 cursor-pointer") do
        form.check_box(field, class: "sr-only peer") + tag.span(class: LOCATION_SWITCH_TRACK_CLASS)
      end
      name + switch
    end
  end

  private

  def location_form_error_tab(attribute)
    LOCATION_FORM_ERROR_TABS.find { |_tab, pattern| attribute.to_s.match?(pattern) }&.first || "details"
  end
end
