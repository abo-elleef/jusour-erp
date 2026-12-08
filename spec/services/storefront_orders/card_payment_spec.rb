# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Storefront card payment (Paymob)" do
  include_context "storefront orders setup"

  let!(:account) { enable_paymob! }
  let(:card_method) { account.sales_payment_method }
  let(:client) { instance_double(Paymob::Client) }

  before do
    allow(Paymob::Client).to receive(:new).and_return(client)
    allow(client).to receive(:create_intention).and_return(
      "id" => "pi_test_1", "client_secret" => "cs_1", "intention_order_id" => 217_503_754
    )
    allow(client).to receive(:checkout_url) { |secret| "https://eg.checkout.paymob.com/?clientSecret=#{secret}" }
  end

  def card_order(**overrides)
    StorefrontOrders::SubmitService.call(storefront: storefront, params: order_params(payment_choice: "card", **overrides)).request
  end

  def start(request)
    StorefrontOrders::StartCardPayment.call(request: request, notification_url: "https://x/webhooks/paymob/acme-dental",
                                            redirection_url: "https://x/orders/#{request.token}")
  end

  describe "account setup" do
    it "creates a gateway card method on a new Paymob treasury, hidden from reps and the transfer list" do
      expect(card_method).to have_attributes(gateway: "paymob", requires_approval: false, requires_proof_image: false,
                                             storefront_enabled: false)
      expect(card_method.treasury.name).to eq("Paymob")
      expect(Sales::PaymentMethod.manual).not_to include(card_method)
      expect(StorefrontOrders.payment_methods).not_to include(card_method)
      expect(account.reload.secret_key).to eq("egy_sk_test_abc")
    end

    it "keeps a stored key when the field is left blank, and refuses live keys in test mode" do
      Paymob::AccountSetup.call(account: account, params: { secret_key: "", mode: "test" })
      expect(account.reload.secret_key).to eq("egy_sk_test_abc")

      expect(Paymob::AccountSetup.call(account: account, params: { secret_key: "egy_sk_live_x" })).to be(false)
    end
  end

  describe "submitting" do
    it "saves an awaiting_payment order on the card method without telling staff yet" do
      request = nil
      expect { request = card_order }.not_to change(Notification, :count)
      expect(request).to have_attributes(status: "awaiting_payment", payment_choice: "card", sales_payment_method: card_method)
    end

    it "needs an email and a ready Paymob account" do
      result = StorefrontOrders::SubmitService.call(storefront: storefront, params: order_params(payment_choice: "card", email: ""))
      expect(result.error).to eq(:missing_email)

      account.update!(enabled: false)
      result = StorefrontOrders::SubmitService.call(storefront: storefront, params: order_params(payment_choice: "card"))
      expect(result.error).to eq(:bad_payment)
    end

    it "opens a Paymob intention for the exact total, items adding up, with a per-attempt reference" do
      request = card_order(fulfillment: "delivery", delivery_area_id: area.id, address: "12 Merghany St")
      result = start(request)

      expect(result.checkout_url).to include("cs_1")
      expect(client).to have_received(:create_intention).with(hash_including(amount_cents: request.total_cents,
                                                                              reference: "#{request.token}.1"))
      items = nil
      expect(client).to have_received(:create_intention) { |args| items = args[:items] }
      expect(items.sum { |i| i[:amount] }).to eq(request.total_cents)
      expect(request.reload).to have_attributes(payment_attempts: 1, paymob_intention_id: "pi_test_1")
    end
  end

  describe "recording Paymob's result" do
    let(:request) { card_order.tap { |r| start(r) } }

    it "turns a successful payment into a confirmed, paid invoice settled into the Paymob treasury" do
      expect do
        StorefrontOrders::RecordPayment.call(request: request, transaction: paymob_transaction(request), source: "webhook")
      end.to change { card_method.treasury.reload.balance_cents }.by(request.total_cents)

      request.reload
      invoice = request.customer_invoice
      expect(request).to have_attributes(status: "converted", paymob_transaction_id: "192036465", paid_amount_cents: request.total_cents)
      expect(invoice).to have_attributes(status: "confirmed", payment_status: "paid", payment_method: "online",
                                         sales_payment_method: card_method, user: web_rep, total_cents: request.total_cents)
      expect(JournalEntry.for_source(invoice)).to exist
      expect(Notification.where(recipient: web_rep).last.params["message_key"]).to eq("storefront_order_paid")
    end

    it "can't be cancelled in the app, which would not refund the card" do
      StorefrontOrders::RecordPayment.call(request: request, transaction: paymob_transaction(request), source: "webhook")
      invoice = request.reload.customer_invoice
      expect(invoice.cancel_blocked_reason).to eq(:cancel_paid_by_gateway)
      expect { Sales::CancelCustomerInvoiceService.new(invoice, owner, reason: "test").call }
        .to raise_error(Sales::CancelCustomerInvoiceService::Error)
    end

    it "is safe to receive twice" do
      2.times { StorefrontOrders::RecordPayment.call(request: request, transaction: paymob_transaction(request), source: "webhook") }
      expect(CustomerInvoice.count).to eq(1)
      expect(card_method.treasury.reload.balance_cents).to eq(request.total_cents)
    end

    it "sends a delivery straight to waiting for shipping" do
      delivery = card_order(fulfillment: "delivery", delivery_area_id: area.id, address: "12 Merghany St", phone: "01112345678")
      start(delivery)
      StorefrontOrders::RecordPayment.call(request: delivery, transaction: paymob_transaction(delivery), source: "webhook")
      expect(delivery.reload.customer_invoice).to have_attributes(shipping_status: "waiting_for_shipping", shipping_company: courier)
    end

    it "marks a declined card as failed, and a later success still confirms it" do
      StorefrontOrders::RecordPayment.call(request: request, transaction: paymob_transaction(request, success: false, id: 1), source: "webhook")
      expect(request.reload).to be_payment_failed

      StorefrontOrders::RecordPayment.call(request: request, transaction: paymob_transaction(request, id: 2), source: "webhook")
      expect(request.reload).to be_converted
    end

    it "parks a wrong amount for attention and books nothing" do
      StorefrontOrders::RecordPayment.call(request: request, transaction: paymob_transaction(request, amount_cents: 100), source: "webhook")

      expect(request.reload).to have_attributes(status: "needs_attention", attention_reason: "amount_mismatch")
      expect(CustomerInvoice.count).to eq(0)
      expect(Notification.where(recipient: [web_rep, owner]).pluck(:params).map { |p| p["message_key"] })
        .to include("storefront_order_needs_attention")
    end

    it "parks a payment on a rejected order, and a second payment on a paid one" do
      request.update!(status: "rejected")
      StorefrontOrders::RecordPayment.call(request: request, transaction: paymob_transaction(request), source: "webhook")
      expect(request.reload.attention_reason).to eq("not_open")

      other = card_order(phone: "01112345678").tap { |r| start(r) }
      StorefrontOrders::RecordPayment.call(request: other, transaction: paymob_transaction(other, id: 10), source: "webhook")
      StorefrontOrders::RecordPayment.call(request: other, transaction: paymob_transaction(other, id: 11), source: "webhook")
      expect(other.reload).to have_attributes(status: "needs_attention", attention_reason: "duplicate_payment")
    end

    it "keeps nothing when the invoice fails, and confirms on retry once fixed" do
      card_method.treasury.update!(active: false)
      allow(Sales::SettlementTreasury).to receive(:for).and_return(nil)
      allow_any_instance_of(CustomerInvoice).to receive(:treasury).and_return(nil)

      StorefrontOrders::RecordPayment.call(request: request, transaction: paymob_transaction(request), source: "webhook")
      expect(request.reload).to have_attributes(status: "needs_attention", attention_reason: "confirm_failed", customer_invoice_id: nil)
      expect(CustomerInvoice.count).to eq(0)

      allow(Sales::SettlementTreasury).to receive(:for).and_call_original
      allow_any_instance_of(CustomerInvoice).to receive(:treasury).and_call_original
      card_method.treasury.update!(active: true)
      expect(StorefrontOrders::AutoConfirm.call(request: request)).to be_present
      expect(request.reload).to be_converted
    end
  end

  describe "sweep" do
    it "asks Paymob about a quiet order and expires one left unpaid for a day" do
      paid = card_order.tap { |r| start(r) }
      stale = card_order(phone: "01112345678").tap { |r| start(r) }
      paid.update_columns(created_at: 10.minutes.ago)
      stale.update_columns(created_at: 2.days.ago)
      allow(client).to receive(:inquire).with(paid.paymob_reference).and_return(paymob_transaction(paid))
      allow(client).to receive(:inquire).with(stale.paymob_reference).and_return({})

      StorefrontOrders::SweepCardPayments.call

      expect(paid.reload).to be_converted
      expect(stale.reload).to be_expired
    end
  end
end
