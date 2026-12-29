# frozen_string_literal: true

# Pages that belong to one customer or employee (orders, receipts, sign-in):
# search engines must never list them, even when a link to one is shared.
module HiddenFromSearch
  extend ActiveSupport::Concern

  included do
    before_action { response.set_header("X-Robots-Tag", "noindex") }
  end
end
