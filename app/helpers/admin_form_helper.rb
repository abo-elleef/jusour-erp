# frozen_string_literal: true

# The look shared by the card-style admin forms (leads, customers): labels,
# cards, inputs with an icon at the start, selects with an arrow, option chips.
# Icons and arrows are absolutely placed, so wrap them with their input in a
# `relative` element.
module AdminFormHelper
  FORM_LABEL_CLASS = "block text-xs font-semibold text-gray-600 mb-1.5"
  FORM_CARD_CLASS = "rounded-2xl border border-gray-200 bg-white shadow-sm p-5 sm:p-6"
  FORM_HEADING_CLASS = "text-sm font-bold text-gray-900 mb-5"
  FORM_INPUT_BASE = "w-full rounded-xl border border-gray-200 bg-white py-2.5 text-sm text-gray-900 shadow-xs " \
    "transition-colors hover:border-gray-300 focus:border-amber-500 focus:ring-amber-500"

  FORM_INPUT_CLASSES = {
    plain: "#{FORM_INPUT_BASE} px-3.5",
    icon: "#{FORM_INPUT_BASE} ps-10 pe-3.5",
    # px-10 on both sides for values that may run against the page (phone,
    # email, an English name), so the icon never covers them.
    either_way: "#{FORM_INPUT_BASE} px-10 rtl:text-right",
    select: "#{FORM_INPUT_BASE} ps-3.5 pe-9 appearance-none cursor-pointer",
    icon_select: "#{FORM_INPUT_BASE} ps-10 pe-9 appearance-none cursor-pointer"
  }.freeze

  # A label wrapping an sr-only radio. `relative` anchors that radio, which
  # otherwise stretches the page past its scroll area.
  FORM_CHIP_CLASS = "relative rounded-full border border-gray-200 px-3 py-1.5 text-xs font-semibold text-gray-600 " \
    "cursor-pointer transition-colors hover:border-gray-300 hover:bg-gray-50 has-[:checked]:border-amber-500 " \
    "has-[:checked]:bg-amber-50 has-[:checked]:text-amber-900 has-[:focus-visible]:ring-2 has-[:focus-visible]:ring-amber-300"

  FORM_ICON_PATHS = {
    user: "M15.75 6a3.75 3.75 0 1 1-7.5 0 3.75 3.75 0 0 1 7.5 0ZM4.5 20.118a7.5 7.5 0 0 1 15 0A17.933 17.933 0 0 1 12 21.75c-2.676 0-5.216-.584-7.5-1.632Z",
    phone: "M2.25 6.75c0 8.284 6.716 15 15 15h2.25a2.25 2.25 0 0 0 2.25-2.25v-1.372c0-.516-.351-.966-.852-1.091l-4.423-1.106c-.44-.11-.902.055-1.173.417l-.97 1.293c-.282.376-.769.542-1.21.38a12.035 12.035 0 0 1-7.143-7.143c-.162-.441.004-.928.38-1.21l1.293-.97c.363-.271.527-.734.417-1.173L6.963 3.102a1.125 1.125 0 0 0-1.091-.852H4.5A2.25 2.25 0 0 0 2.25 4.5v2.25Z",
    email: "M21.75 6.75v10.5a2.25 2.25 0 0 1-2.25 2.25h-15a2.25 2.25 0 0 1-2.25-2.25V6.75m19.5 0A2.25 2.25 0 0 0 19.5 4.5h-15a2.25 2.25 0 0 0-2.25 2.25m19.5 0v.243a2.25 2.25 0 0 1-1.07 1.916l-7.5 4.615a2.25 2.25 0 0 1-2.36 0L3.32 8.91a2.25 2.25 0 0 1-1.07-1.916V6.75",
    pin: "M15 10.5a3 3 0 1 1-6 0 3 3 0 0 1 6 0Z M19.5 10.5c0 7.142-7.5 11.25-7.5 11.25S4.5 17.642 4.5 10.5a7.5 7.5 0 1 1 15 0Z",
    branch: "M2.25 21h19.5M3.75 3v18m16.5-18v18M9 6.75h1.5m-1.5 3h1.5m-1.5 3h1.5m3-6H15m-1.5 3H15m-1.5 3H15M9 21v-3.375c0-.621.504-1.125 1.125-1.125h3.75c.621 0 1.125.504 1.125 1.125V21M3 3h18"
  }.freeze

  def form_input_class(kind = :plain) = FORM_INPUT_CLASSES.fetch(kind)

  # top: true lines the icon up with the first line of a text area.
  def form_input_icon(name, top: false)
    form_svg(FORM_ICON_PATHS.fetch(name), stroke_width: "1.75",
      class: "pointer-events-none absolute start-3.5 #{top ? 'top-3' : 'top-1/2 -translate-y-1/2'} h-4 w-4 text-gray-400")
  end

  def form_select_arrow
    form_svg("m19.5 8.25-7.5 7.5-7.5-7.5", stroke_width: "2",
      class: "pointer-events-none absolute end-3.5 top-1/2 -translate-y-1/2 h-3.5 w-3.5 text-gray-400")
  end

  private

  def form_svg(path, stroke_width:, **options)
    tag.svg(tag.path(d: path, "stroke-linecap": "round", "stroke-linejoin": "round"),
      viewBox: "0 0 24 24", fill: "none", stroke: "currentColor", "stroke-width": stroke_width, "aria-hidden": "true", **options)
  end
end
