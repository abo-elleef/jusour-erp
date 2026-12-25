# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Refunding a storefront card payment (Paymob)" do
  include_context "storefront orders setup"

  let!(:account) { enable_paymob! }
  let(:treasury) { account.sales_payment_method.treasury }
  let(:client) { instance_double(Paymob::Client) }
  # What Paymob says about the payment before we refund it.
  let(:at_paymob) { {} }

  before do
    allow(Paymob::Client).to receive(:new).and_return(client)
    allow(client).to receive(:transaction) { |id| { "id" => id.to_i, "success" => true, "refunded_amount_cents" => 0 }.merge(at_paymob) }
    allow(client).to receive(:refund).and_return("id" => 999, "success" => true, "pending" => false)
  end

  def order(**overrides)
    StorefrontOrders::SubmitService.call(storefront: storefront, params: order_params(payment_choice: "card", **overrides))
                                   .request.tap { |r| r.update!(payment_attempts: 1) }
  end

  def pay(request, **options)
    StorefrontOrders::RecordPayment.call(request: request, transaction: paymob_transaction(request, **options), source: "webhook")
    request.reload
  end

  def cancel(invoice, reason: "Out of stock")
    StorefrontOrders::CancelPaidInvoice.call(invoice: CustomerInvoice.find(invoice.id), user: owner, reason: reason)
  end

  describe "a paid invoice" do
    let(:request) { pay(order) }
    let(:invoice) { request.customer_invoice }

    it "refunds the card in full, then undoes the stock, the treasury and the journal" do
      stock = -> { IngredientLocation.where(location: branch).order(:ingredient_id).pluck(:quantity_on_hand) }
      new_order = order
      before = stock.call
      pay(new_order)
      paid_invoice = new_order.customer_invoice

      cancel(paid_invoice)

      expect(client).to have_received(:refund).once.with(transaction_id: "192036465", amount_cents: new_order.total_cents)
      expect(paid_invoice.reload).to have_attributes(status: "void", void_reason: "Out of stock", voided_by: owner)
      expect(treasury.reload.balance_cents).to eq(0)
      expect(JournalEntry.for_source(paid_invoice)).to be_empty
      expect(stock.call.sum).to eq(before.sum)
      expect(new_order.reload).to have_attributes(status: "refunded", refund_started_at: nil)
      expect(new_order.card_refunds["192036465"]).to include("amount_cents" => new_order.total_cents, "refund_id" => "999", "by_id" => owner.id)
    end

    it "changes nothing when Paymob refuses" do
      allow(client).to receive(:refund).and_raise(Paymob::Error.new("Paymob /refund failed (HTTP 400): insufficient balance", reason: "insufficient balance"))

      expect { cancel(invoice) }.to raise_error(StorefrontOrders::CancelPaidInvoice::Error, /insufficient balance/) { |e|
        expect(e.message).not_to include("HTTP")
      }
      expect(request.reload.payment_events.last["error"]).to include("HTTP 400")
      expect(invoice.reload).to be_confirmed
      expect(treasury.reload.balance_cents).to eq(request.total_cents)
      expect(request.reload).to have_attributes(status: "converted", refund_started_at: nil, card_refunds: {})
    end

    it "treats an unsuccessful reply as a refusal" do
      allow(client).to receive(:refund).and_return("id" => 5, "success" => false, "data" => { "message" => "Not allowed" })
      expect { cancel(invoice) }.to raise_error(StorefrontOrders::CancelPaidInvoice::Error, /Not allowed/)
      expect(invoice.reload).to be_confirmed
    end

    it "never refunds twice after a timeout: the retry asks Paymob and only does the books" do
      allow(client).to receive(:refund).and_raise(Paymob::NoAnswer, "timeout")
      expect { cancel(invoice) }.to raise_error(StorefrontOrders::CancelPaidInvoice::Error)
      expect(invoice.reload).to be_confirmed
      expect(request.reload).to be_refund_unsettled

      # At once: someone may still be waiting for the answer.
      expect { cancel(invoice) }.to raise_error(StorefrontOrders::CancelPaidInvoice::Error)

      request.update_columns(refund_started_at: 3.minutes.ago)
      allow(client).to receive(:transaction).and_return("id" => 192_036_465, "is_refunded" => true,
                                                         "refunded_amount_cents" => request.total_cents)
      cancel(invoice)

      expect(client).to have_received(:refund).once
      expect(invoice.reload).to be_void
      expect(request.reload).to be_refunded
    end

    it "keeps a pending refund unsettled" do
      allow(client).to receive(:refund).and_return("id" => 5, "success" => false, "pending" => true)
      expect { cancel(invoice) }.to raise_error(StorefrontOrders::CancelPaidInvoice::Error)
      expect(request.reload).to be_refund_unsettled
    end

    context "when it was voided in the Paymob dashboard" do
      let(:at_paymob) { { "is_voided" => true } }

      it "only undoes the books" do
        cancel(invoice)
        expect(client).not_to have_received(:refund)
        expect(invoice.reload).to be_void
      end
    end

    context "when part of it was refunded in the Paymob dashboard" do
      let(:at_paymob) { { "is_refunded" => true, "refunded_amount_cents" => 100 } }

      it "stops and says so" do
        expect { cancel(invoice) }.to raise_error(StorefrontOrders::CancelPaidInvoice::Error)
        expect(client).not_to have_received(:refund)
        expect(invoice.reload).to be_confirmed
      end
    end

    it "alerts staff when the books fail after the refund, and a second cancel doesn't refund again" do
      allow_any_instance_of(Sales::CancelCustomerInvoiceService).to receive(:call).and_raise(Sales::CancelCustomerInvoiceService::Error, "boom")
      expect { cancel(invoice) }.to raise_error(StorefrontOrders::CancelPaidInvoice::Error, /boom/)
      expect(request.reload).to have_attributes(status: "needs_attention", attention_reason: "refund_not_booked")
      expect(Notification.where(recipient: owner).last.params["message_key"]).to eq("storefront_order_needs_attention")
      expect(request.refund_target).to be_nil

      allow_any_instance_of(Sales::CancelCustomerInvoiceService).to receive(:call).and_call_original
      cancel(invoice)
      expect(client).to have_received(:refund).once
      expect(invoice.reload).to be_void
      expect(request.reload).to have_attributes(status: "refunded", attention_reason: nil)
    end

    it "needs a reason, and asks nothing of Paymob without one or once shipped" do
      expect { cancel(invoice, reason: " ") }.to raise_error(StorefrontOrders::CancelPaidInvoice::Error)
      invoice.update_columns(dispatched_at: Time.current)
      expect { cancel(invoice) }.to raise_error(StorefrontOrders::CancelPaidInvoice::Error)
      expect(client).not_to have_received(:refund)
    end

    it "can't be cancelled without the refund, nor shipped once the refund started" do
      expect { Sales::CancelCustomerInvoiceService.new(invoice, owner, reason: "x").call }
        .to raise_error(Sales::CancelCustomerInvoiceService::Error)

      delivery = pay(order(fulfillment: "delivery", delivery_area_id: area.id, address: "12 Merghany St", phone: "01112345678"), id: 77)
      delivery.update!(refund_started_at: 1.hour.ago)
      expect { Sales::DispatchCustomerInvoiceService.new(delivery.customer_invoice.reload, owner).call }
        .to raise_error(Sales::DispatchCustomerInvoiceService::Error)
    end

    it "ignores Paymob's own notice of the refund and a late repeat of the payment" do
      cancel(invoice)
      pay(request, id: 999, "has_parent_transaction" => true, "is_refund" => true)
      pay(request)
      expect(request).to be_refunded
      expect(request.refund_target).to be_nil
    end
  end

  describe "money no invoice covers" do
    def refund(request) = StorefrontOrders::RefundOrder.call(request: request, user: owner)

    it "gives back the amount actually paid when it was wrong" do
      request = pay(order, amount_cents: 1_000)
      expect(refund(request)).to be_ok
      expect(client).to have_received(:refund).with(transaction_id: "192036465", amount_cents: 1_000)
      expect(request.reload).to be_refunded
    end

    it "gives back only the second payment and leaves the invoice alone" do
      request = pay(pay(order, id: 10), id: 11)
      expect(request.attention_reason).to eq("duplicate_payment")

      expect(refund(request)).to be_ok
      expect(client).to have_received(:refund).once.with(transaction_id: "11", amount_cents: request.total_cents)
      expect(request.reload).to be_converted
      expect(request.customer_invoice).to be_confirmed

      pay(request, id: 11)
      expect(request).to be_converted
      expect(refund(request).error).to eq(:nothing_to_refund)
    end

    it "gives back both payments of a closed order, one at a time" do
      request = order
      request.update!(status: "rejected")
      pay(pay(request, id: 10), id: 11)

      refund(request)
      expect(request.reload).to be_needs_attention
      refund(request)
      expect(request.reload).to be_refunded
      expect(request.card_refunds.keys).to contain_exactly("10", "11")
    end

    it "can't be invoiced while a refund is unsettled or done" do
      request = pay(order, amount_cents: 1_000)
      request.update!(attention_reason: "confirm_failed", refund_started_at: 1.hour.ago)
      expect(StorefrontOrders::ConvertService.call(request: request, user: owner).error).to eq(:not_pending)

      refund(request)
      expect(StorefrontOrders::ConvertService.call(request: request.reload, user: owner).error).to eq(:not_pending)
    end

    it "says so when the keys are gone" do
      request = pay(order, amount_cents: 1_000)
      account.update_columns(api_key: nil)
      expect(refund(request).error).to eq(:refund_no_account)
    end
  end
end
