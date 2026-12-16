# frozen_string_literal: true

module DayReviewHelper
  # A DayReview::Door::Figure as text: bare amount, over/short with its sign, or count.
  def day_review_figure(figure)
    case figure.kind
    when :money then format_amount(figure.value)
    when :signed_money then tag.bdi("#{'+' if figure.value.positive?}#{format_amount(figure.value)}", dir: "ltr")
    else number_with_delimiter(figure.value)
    end
  end
end
