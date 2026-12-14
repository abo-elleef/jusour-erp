# frozen_string_literal: true

module Receipts
  # The online receipt's address (ReceiptsController#show), for links that leave
  # the app: the SMS receipt and the claim QR on the printed receipt. APP_HOST is
  # the same host the mailers use.
  module PublicUrl
    module_function

    # Production has no sensible default: a QR pointing at localhost would fail
    # for every guest, so it is not printed until APP_HOST is set.
    def available?
      ENV["APP_HOST"].present? || !Rails.env.production?
    end

    def for(order)
      Rails.application.routes.url_helpers.receipt_url(
        token: order.receipt_token,
        host: ENV.fetch("APP_HOST", "localhost:3000"),
        protocol: Rails.env.production? ? "https" : "http"
      )
    end
  end
end
