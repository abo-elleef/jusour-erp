# frozen_string_literal: true

module CustomerSignIn
  # Checks a code typed on the public menu (journey step 5). On success the
  # phone is proven: its customer is found the way cashiers' typed numbers are
  # matched (OnlineOrders::FindOrCreateCustomer.lookup) or created, marked
  # phone_verified_at, and the browser gets a CustomerDevice. The caller puts
  # the returned token in the cookie.
  #
  # A proven phone gets a Customer straight away (plan decision 5): unlike an
  # unverified self-order, it can't be spam. Its earlier guest requests with the
  # same phone are linked to it, so they show in its recent orders.
  #
  # The usual journey asks for the code on the status page of an order just
  # sent (order_token). That order is then marked verified_phone too, so the
  # cashier sees it before accepting. Older requests with the same phone are
  # only linked, not marked: anyone could have typed that number on them.
  class VerifyCode
    Result = Struct.new(:error, :customer, :token, :attempts_left, keyword_init: true) do
      def ok? = error.nil?
    end

    def self.call(...)
      new(...).call
    end

    def initialize(company:, phone:, code:, name: nil, user_agent: nil, order_token: nil, now: Time.current)
      @company = company
      @order_token = order_token.presence
      @phone = Phones::EgyptianMobile.normalize(phone)
      @code = code.to_s.tr(Phones::EgyptianMobile::ARABIC_DIGITS, Phones::EgyptianMobile::LATIN_DIGITS).gsub(/\D/, "")
      @name = name.to_s.strip.first(80).presence
      @user_agent = user_agent
      @now = now
    end

    def call
      return Result.new(error: :invalid_phone) unless @phone

      row = CustomerPhoneCode.unscoped_by_company.where(company_id: @company.id, phone: @phone)
                             .usable(@now).order(created_at: :desc).first
      return Result.new(error: :expired) unless row

      unless row.try!(@code, now: @now)
        left = CustomerPhoneCode::MAX_ATTEMPTS - row.reload.attempts
        return Result.new(error: left.positive? ? :wrong_code : :expired, attempts_left: left)
      end

      Current.set(company: @company) do
        customer = find_or_create_customer
        return Result.new(error: :blocked) if customer.blocked?

        customer.update_columns(phone_verified_at: @now, updated_at: @now) unless customer.phone_verified?
        OnlineOrderRequest.where(phone: @phone, customer_id: nil).update_all(customer_id: customer.id)
        if @order_token
          OnlineOrderRequest.where(token: @order_token, phone: @phone, customer_id: customer.id)
                            .update_all(verified_phone: true, updated_at: @now)
        end
        _device, token = CustomerDevice.start!(customer: customer, phone: @phone, user_agent: @user_agent, now: @now)
        Result.new(customer: customer, token: token)
      end
    end

    private

    def find_or_create_customer
      OnlineOrders::FindOrCreateCustomer.lookup(@phone) || create_customer
    end

    def create_customer
      Customer.transaction(requires_new: true) do
        Customer.create!(name: @name, phone: @phone, skip_phone_length_check: true)
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
      OnlineOrders::FindOrCreateCustomer.lookup(@phone) || raise
    end
  end
end
