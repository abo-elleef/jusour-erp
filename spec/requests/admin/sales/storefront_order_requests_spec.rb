# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Sales storefront order requests", type: :request do
  include Devise::Test::IntegrationHelpers
  include_context "storefront orders setup"

  let!(:order_request) do
    StorefrontOrders::SubmitService.call(storefront: storefront, params: order_params).request
  end

  def rep_with(*permissions)
    role = Role.create!(company: company, name: "Rep #{SecureRandom.hex(2)}", key: "rep_#{SecureRandom.hex(3)}",
                        permissions: permissions)
    create(:user, company: company, role: "custom", role_id: role.id)
  end

  before { web_rep.update!(role: "custom", role_id: Role.create!(company: company, name: "Web", key: "web_#{SecureRandom.hex(3)}", permissions: %w[customers:manage]).id) }

  it "lists and shows web orders to the web rep" do
    sign_in web_rep

    get admin_sales_storefront_order_requests_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Dr. Mona", admin_sales_storefront_order_request_path(order_request))

    get admin_sales_storefront_order_request_path(order_request)
    expect(response.body).to include("Mouth mirror", convert_admin_sales_storefront_order_request_path(order_request))
  end

  it "keeps other reps out" do
    sign_in rep_with("customers:manage")
    get admin_sales_storefront_order_requests_path
    expect(response).to redirect_to(admin_root_path)
  end

  it "converts into a draft invoice and opens it for editing" do
    sign_in owner
    post convert_admin_sales_storefront_order_request_path(order_request)

    invoice = CustomerInvoice.last
    expect(response).to redirect_to(edit_admin_sales_customer_invoice_path(invoice))
    expect(invoice).to be_draft
    expect(order_request.reload).to be_converted
  end

  it "rejects with a reason the visitor sees" do
    sign_in owner
    post reject_admin_sales_storefront_order_request_path(order_request), params: { reject_reason: "out_of_stock" }

    expect(response).to redirect_to(admin_sales_storefront_order_requests_path)
    expect(order_request.reload).to be_rejected

    get public_storefront_order_path(company_slug: company.slug, token: order_request.token)
    expect(response.body).to include("Some products are out of stock")
  end

  it "opens the web order from the notification" do
    notification = Notification.find_by(recipient: web_rep)
    expect(notification.target_path).to eq(admin_sales_storefront_order_request_path(order_request))
  end

  it "shows a parked card payment and confirms it on retry" do
    enable_paymob!
    card = StorefrontOrders::SubmitService.call(storefront: storefront, params: order_params(payment_choice: "card", phone: "01112345678")).request
    card.update!(paid_at: Time.current, paid_amount_cents: card.total_cents, paymob_transaction_id: "55",
                 status: "needs_attention", attention_reason: "confirm_failed", attention_detail: "Treasury closed")
    sign_in owner

    get admin_sales_storefront_order_request_path(card)
    expect(response.body).to include("Treasury closed", retry_confirm_admin_sales_storefront_order_request_path(card))

    post retry_confirm_admin_sales_storefront_order_request_path(card)
    expect(card.reload).to be_converted
    expect(response).to redirect_to(admin_sales_customer_invoice_path(card.customer_invoice))
  end

  it "never offers the Paymob card method on the rep's invoice form" do
    method = enable_paymob!.sales_payment_method
    sign_in owner
    get new_admin_sales_customer_invoice_path
    expect(response.body).not_to include(method.id)
  end

  describe "refunding a card payment" do
    let(:client) { instance_double(Paymob::Client, transaction: { "id" => 192_036_465, "refunded_amount_cents" => 0 },
                                                   refund: { "id" => 9, "success" => true }) }
    let(:card) do
      StorefrontOrders::SubmitService.call(storefront: storefront, params: order_params(payment_choice: "card", phone: "01112345678"))
                                     .request.tap { |r| r.update!(payment_attempts: 1) }
    end

    before do
      enable_paymob!
      allow(Paymob::Client).to receive(:new).and_return(client)
    end

    def pay(**options)
      StorefrontOrders::RecordPayment.call(request: card, transaction: paymob_transaction(card, **options), source: "webhook")
      card.reload
    end

    it "gives back a wrong amount from the web order page, and the visitor sees it" do
      pay(amount_cents: 1_000)
      sign_in owner
      get admin_sales_storefront_order_request_path(card)
      expect(response.body).to include(refund_admin_sales_storefront_order_request_path(card))

      post refund_admin_sales_storefront_order_request_path(card)
      expect(card.reload).to be_refunded

      get admin_sales_storefront_order_request_path(card, locale: "en")
      expect(response.body).to include("Refunded 10.00")
      expect(response.body).not_to include(refund_admin_sales_storefront_order_request_path(card))
      get public_storefront_order_path(company_slug: company.slug, token: card.token)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("your payment was refunded")
    end

    it "cancels and refunds from the invoice page, saying what goes back to the card" do
      invoice = pay.customer_invoice
      sign_in owner
      get admin_sales_customer_invoice_path(invoice, locale: "en")
      expect(response.body).to include("goes back to the customer&#39;s card")

      patch void_admin_sales_customer_invoice_path(invoice), params: { void_reason: "Out of stock" }
      expect(invoice.reload).to be_void
      expect(client).to have_received(:refund).once
      get admin_sales_storefront_order_request_path(card)
      expect(response.body).to include(admin_sales_customer_invoice_path(invoice))
    end

    it "shows Paymob's refusal and keeps the invoice" do
      invoice = pay.customer_invoice
      allow(client).to receive(:refund).and_raise(Paymob::Error, "insufficient balance")
      sign_in owner
      patch void_admin_sales_customer_invoice_path(invoice), params: { void_reason: "Out of stock" }
      expect(flash[:alert]).to include("insufficient balance")
      expect(invoice.reload).to be_confirmed
    end

    it "needs the refund permission" do
      invoice = pay.customer_invoice
      sign_in rep_with("customers:manage", "sales:see_all")
      get admin_sales_customer_invoice_path(invoice, locale: "en")
      expect(response.body).to include("You need the permission to refund orders")
      expect(response.body).not_to include("cancel-invoice-dialog")
      patch void_admin_sales_customer_invoice_path(invoice), params: { void_reason: "x" }
      expect(invoice.reload).to be_confirmed

      card.update!(status: "needs_attention", attention_reason: "amount_mismatch", customer_invoice: nil)
      post refund_admin_sales_storefront_order_request_path(card)
      expect(client).not_to have_received(:refund)
    end
  end
end
