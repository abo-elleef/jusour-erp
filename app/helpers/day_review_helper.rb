# frozen_string_literal: true

module DayReviewHelper
  # Chevron icon. :forward and :back follow the reading direction; :down does not.
  def day_review_chevron(direction, css: "w-5 h-5")
    path = direction == :down ? "M5 9l7 7 7-7" : "M9 5l7 7-7 7"
    flip = { forward: "rtl:-scale-x-100", back: "ltr:-scale-x-100" }[direction]
    tag.svg(tag.path(d: path, "stroke-linecap": "round", "stroke-linejoin": "round"),
            class: ["shrink-0", css, flip].compact.join(" "), fill: "none", viewBox: "0 0 24 24",
            stroke: "currentColor", "stroke-width": "2", "aria-hidden": "true")
  end

  # A DayReview::Door::Figure as text: bare amount, over/short with its sign, or count.
  def day_review_figure(figure)
    case figure.kind
    when :money then format_amount(figure.value)
    when :signed_money then tag.bdi("#{'+' if figure.value.positive?}#{format_amount(figure.value)}", dir: "ltr")
    else number_with_delimiter(figure.value)
    end
  end

  # When a document was entered: date and time, amber when that was outside the
  # business day being viewed (+window+, from BusinessDay.range).
  def day_review_entered_at(time, window)
    tag.span(l(time, format: :short), class: window.cover?(time) ? "text-gray-600" : "font-semibold text-amber-700")
  end
end
