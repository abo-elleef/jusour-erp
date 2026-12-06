# frozen_string_literal: true

module StorefrontOrders
  # Sales accepts a storefront order: it becomes a normal draft CustomerInvoice,
  # recorded by the reviewer, which they then check and confirm on the usual
  # invoice page. From there the existing flow runs unchanged — an online method
  # goes to the payment approval queue, cash and cash-on-delivery confirm.
  #
  # The customer is found by phone (same matching as restaurant self-orders) or
  # created now; a new customer is assigned to the storefront's web rep.
  # Prices are the ones the visitor was shown when they sent it.
  class ConvertService
    Result = Struct.new(:invoice, :error, :details, keyword_init: true) do
      def ok? = error.nil?
    end

    def self.call(...) = new(...).call

    def initialize(request:, user:)
      @request = request
      @user = user
    end

    def call
      @request.with_lock do
        return Result.new(error: :not_pending) unless @request.pending_review?

        ActiveRecord::Base.transaction(requires_new: true) do
          customer = find_or_create_customer
          invoice = build_invoice(customer)
          unless invoice.save
            @failed = invoice.errors.full_messages
            raise ActiveRecord::Rollback
          end

          invoice.payment_proof_image.attach(@request.payment_proof_image.blob) if @request.payment_proof_image.attached?
          @request.update!(status: "converted", customer: customer, customer_invoice: invoice,
                           decided_by: @user, decided_at: Time.current)
          AuditLogEntry.record!(action: "storefront_order.convert", record: invoice, user: @user,
                                changes_snapshot: { "storefront_order_request_id" => @request.id })
          @invoice = invoice
        end
      end
      return Result.new(error: :invalid, details: @failed) if @failed

      Result.new(invoice: @invoice)
    end

    private

    def web_rep = @request.storefront.web_rep_user

    def find_or_create_customer
      customer = @request.customer || OnlineOrders::FindOrCreateCustomer.lookup(@request.phone) ||
                 OnlineOrders::FindOrCreateCustomer.create(@request)
      if customer.previously_new_record?
        customer.update!(assigned_user: web_rep || @user,
                         email: (@request.email if @request.email.present? && !Customer.exists?(email: @request.email)))
      end
      remember_address(customer)
      customer
    end

    def remember_address(customer)
      return unless @request.delivery? && @request.address.present?
      return if customer.addresses.exists?(address: @request.address)

      customer.addresses.create!(address: @request.address, label: @request.delivery_area&.name)
    end

    def build_invoice(customer)
      invoice = CustomerInvoice.new(
        company: @request.company, customer: customer, user: @user, location: @request.location,
        salesperson: customer.assigned_user || web_rep || @user,
        invoice_date: Date.current, status: "draft",
        fulfillment_method: @request.fulfillment,
        shipping_company: (@request.shipping_company if @request.delivery?),
        delivery_fee_cents: @request.delivery_fee_cents, standard_delivery_fee_cents: @request.delivery_fee_cents,
        payment_method: @request.invoice_payment_method,
        sales_payment_method: (@request.sales_payment_method if @request.method_payment?),
        notes: notes
      )
      @request.lines.each_with_index do |line, index|
        invoice.customer_invoice_lines.build(
          ingredient_id: line["ingredient_id"], unit: line["unit"], quantity: line["quantity"],
          unit_price_cents: line["unit_price_cents"], position: index
        )
      end
      invoice
    end

    def notes
      [
        I18n.t("sales.storefront_orders.invoice_note", phone: @request.phone),
        (I18n.t("sales.storefront_orders.invoice_address", address: @request.address) if @request.delivery?),
        @request.note
      ].compact.join("\n")
    end
  end
end
