# frozen_string_literal: true

module Orders
  # The guest links an order to their phone from the online receipt, reached by
  # the QR on the printed receipt (ReceiptsController#claim). No code is sent to
  # the phone (user decision): one claim per receipt, only while the order has no
  # customer and within Order::RECEIPT_CLAIM_WINDOW.
  #
  # Linking itself is Orders::LinkCustomerService, so points work as they do for
  # the cashier's link. Two differences, both because the person typing is not
  # staff: only a typed phone is accepted (never a customer id), and a typed name
  # is used only for a new customer, so nobody can name someone else's record.
  class ClaimReceiptService
    Result = Struct.new(:customer, :error, keyword_init: true) do
      def success? = error.nil?
    end

    def self.call(...)
      new(...).call
    end

    def initialize(order:, phone:, name: nil)
      @order = order
      @phone = phone.to_s.gsub(/[\s-]+/, "")
      @name = name.to_s.strip
    end

    def call
      # The cashier's wording ("pick a customer from the list…") is not for guests.
      return failure(I18n.t("receipts.claim.errors.phone")) unless @phone.match?(LinkCustomerService::PHONE_FORMAT)

      @order.with_lock do
        return failure(I18n.t("receipts.claim.errors.unavailable")) unless @order.receipt_claimable?

        known = Customer.find_by(phone: @phone) || Customer.find_by(phone_secondary: @phone)
        linked = LinkCustomerService.call(order: @order, phone: @phone, name: known ? nil : @name)
        return failure(linked.error) unless linked.success?

        @order.update!(customer_claimed_at: Time.current)
        Result.new(customer: linked.customer)
      end
    end

    private

    def failure(message)
      Result.new(error: message)
    end
  end
end
