# frozen_string_literal: true

module Paymob
  # Checks that a transaction callback really came from Paymob: HMAC-SHA512,
  # keyed with the company's HMAC secret, over these fields' values joined in
  # this exact order (Paymob docs, "HMAC Transaction Callback"). The callback
  # carries the hmac as a query parameter.
  module Hmac
    module_function

    FIELDS = %w[
      amount_cents created_at currency error_occured has_parent_transaction id
      integration_id is_3d_secure is_auth is_capture is_refunded is_standalone_payment
      is_voided order.id owner pending source_data.pan source_data.sub_type source_data.type success
    ].freeze

    # obj: the "obj" of a transaction-processed (POST) callback.
    def valid?(obj, received, secret)
      return false if received.blank? || secret.blank? || !obj.is_a?(Hash)

      ActiveSupport::SecurityUtils.secure_compare(digest(obj, secret), received.to_s.downcase)
    end

    def digest(obj, secret)
      OpenSSL::HMAC.hexdigest("SHA512", secret, FIELDS.map { |field| value_at(obj, field) }.join)
    end

    def value_at(obj, path)
      value = path.split(".").reduce(obj) { |node, key| node.is_a?(Hash) ? node[key] : nil }
      value.nil? ? "" : value.to_s
    end
  end
end
