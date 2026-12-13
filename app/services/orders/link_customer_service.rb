# frozen_string_literal: true

module Orders
  # Links a customer to a register order from the phone popup
  # (pos/_customer_phone_dialog): either one picked from the search list, or the
  # typed phone — an existing customer with that number (primary or secondary), or
  # a new one made from it. A typed name only fills a name the customer does not
  # have yet; it never renames a known customer.
  #
  # Used on the cart (PosController#customer_phone) and, until the drawer that took
  # the money closes, on a placed or paid order (Pos::OrdersController#link_customer).
  # An order already completed with no customer earned no points; linking it awards
  # them now, once.
  class LinkCustomerService
    PHONE_FORMAT = /\A\+?\d{8,15}\z/

    Result = Struct.new(:customer, :error, keyword_init: true) do
      def success? = error.nil?
    end

    def self.call(...)
      new(...).call
    end

    def initialize(order:, customer_id: nil, phone: nil, name: nil)
      @order = order
      @customer_id = customer_id.presence
      @phone = phone.to_s.gsub(/[\s-]+/, "")
      @name = name.to_s.strip
    end

    def call
      customer = @customer_id ? Customer.find_by(id: @customer_id) : customer_from_phone
      return customer if customer.is_a?(Result)
      return failure(I18n.t("flash.pos.customer_not_found")) if customer.nil?
      return failure(customer.errors.full_messages.to_sentence) unless customer.persisted? && customer.errors.empty?

      customer.update(name: @name) if customer.name.blank? && @name.present?
      Order.transaction do
        @order.update!(customer: customer)
        award_missed_points!
      end
      Result.new(customer: customer)
    end

    private

    def customer_from_phone
      # The field also searches by name; a name is never a new customer's phone.
      return failure(I18n.t("flash.pos.pickup_phone_required")) unless @phone.match?(PHONE_FORMAT)

      Customer.find_by(phone: @phone) || Customer.find_by(phone_secondary: @phone) ||
        Customer.create(phone: @phone, name: @name.presence)
    end

    # Loyalty::AwardPointsJob runs at completion and finds no customer; this is
    # the points it would have given. Guarded by the earned row, so a second link
    # (after the first was cleared by hand) never pays twice.
    def award_missed_points!
      return unless @order.completed?
      return if LoyaltyTransaction.exists?(order_id: @order.id, transaction_type: "earned")

      Loyalty::AwardPointsService.call(@order)
    end

    def failure(message)
      Result.new(error: message)
    end
  end
end
