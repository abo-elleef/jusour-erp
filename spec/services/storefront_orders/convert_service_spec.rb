# frozen_string_literal: true

require "rails_helper"

RSpec.describe StorefrontOrders::ConvertService do
  include_context "storefront orders setup"

  let(:reviewer) { owner }

  def submitted(**overrides)
    StorefrontOrders::SubmitService.call(storefront: storefront, params: order_params(**overrides)).request
  end

  it "builds a draft invoice at the visitor's prices and creates the customer for the web rep" do
    request = submitted
    result = described_class.call(request: request, user: reviewer)

    expect(result).to be_ok
    invoice = result.invoice
    expect(invoice).to have_attributes(status: "draft", user: reviewer, salesperson: web_rep, location: branch,
                                       payment_method: "cash", fulfillment_method: "pickup", total_cents: 18_900)
    expect(invoice.customer_invoice_lines.map { |l| [l.ingredient.name, l.quantity.to_i, l.unit_price_cents] })
      .to eq([["Mouth mirror", 2, 4_500], ["Nitrile gloves", 1, 9_900]])
    expect(invoice.customer).to have_attributes(name: "Dr. Mona", phone: "01012345678", assigned_user: web_rep,
                                                email: "mona@example.com")
    expect(request.reload).to have_attributes(status: "converted", customer_invoice: invoice, decided_by: reviewer)
    expect(StockAdjustment.count).to eq(0)
  end

  it "keeps the existing customer and their rep" do
    rep = create(:user, company: company)
    customer = create(:customer, company: company, name: "Mona Clinic", phone: "01012345678", assigned_user: rep)

    invoice = described_class.call(request: submitted, user: reviewer).invoice

    expect(invoice.customer).to eq(customer)
    expect(invoice.salesperson).to eq(rep)
    expect(customer.reload.assigned_user).to eq(rep)
  end

  it "carries delivery, courier, fee and address" do
    request = submitted(fulfillment: "delivery", delivery_area_id: area.id, address: "12 Merghany St",
                        payment_choice: "cash_on_delivery")
    invoice = described_class.call(request: request, user: reviewer).invoice

    expect(invoice).to have_attributes(fulfillment_method: "delivery", shipping_company: courier,
                                       payment_method: "cash_on_delivery", delivery_fee_cents: 5_000, total_cents: 23_900)
    expect(invoice.delivery_address).to eq("12 Merghany St")
    expect(invoice.notes).not_to include("12 Merghany St")
    expect(invoice.customer.addresses.pluck(:address)).to eq(["12 Merghany St"])
  end

  it "keeps the standard fee beside the offer's, so the courier is paid in full" do
    area.update!(discount_type: "fixed_amount", discount_value: 20)
    request = submitted(fulfillment: "delivery", delivery_area_id: area.id, address: "12 Merghany St",
                        payment_choice: "cash_on_delivery")
    expect(request).to have_attributes(delivery_fee_cents: 3_000, delivery_fee_discount_cents: 2_000, total_cents: 21_900)

    invoice = described_class.call(request: request, user: reviewer).invoice
    expect(invoice).to have_attributes(standard_delivery_fee_cents: 5_000, delivery_fee_cents: 3_000,
                                       waived_delivery_fee_cents: 2_000, total_cents: 21_900)
  end

  it "ships to the address typed on the website, not the customer's saved default" do
    customer = create(:customer, company: company, name: "Dr. Mona", phone: "01012345678")
    customer.addresses.create!(address: "Old clinic, Heliopolis", is_default: true)
    request = submitted(fulfillment: "delivery", delivery_area_id: area.id, address: "12 Merghany St",
                        payment_choice: "cash_on_delivery")
    invoice = described_class.call(request: request, user: reviewer).invoice

    expect(invoice.customer).to eq(customer)
    expect(invoice.delivery_address).to eq("12 Merghany St")
  end

  it "maps a transfer to an online invoice with the proof, which then goes to the approval queue" do
    request = submitted(payment_choice: "method", sales_payment_method_id: instapay.id, payment_proof_image: proof_upload)
    invoice = described_class.call(request: request, user: reviewer).invoice

    expect(invoice).to have_attributes(payment_method: "online", sales_payment_method: instapay)
    expect(invoice.payment_proof_image).to be_attached

    Sales::ConfirmCustomerInvoiceService.new(invoice, reviewer).call
    expect(invoice.reload.status).to eq("pending_payment_confirmation")
  end

  it "converts only once" do
    request = submitted
    described_class.call(request: request, user: reviewer)

    expect(described_class.call(request: request, user: reviewer).error).to eq(:not_pending)
    expect(CustomerInvoice.count).to eq(1)
  end

  it "leaves nothing behind when the invoice can't be saved" do
    request = submitted
    request.update_columns(quote: request.quote.merge("lines" => [request.lines.first.merge("quantity" => 0)]))

    result = described_class.call(request: request, user: reviewer)

    expect(result.error).to eq(:invalid)
    expect(CustomerInvoice.count).to eq(0)
    expect(Customer.count).to eq(0)
    expect(request.reload).to be_pending_review
  end

  describe StorefrontOrders::RejectService do
    it "records the reason and the staff note" do
      request = submitted
      result = described_class.call(request: request, user: reviewer, reason: "out_of_area", note: "Outside Cairo")

      expect(result).to be_ok
      expect(request.reload).to have_attributes(status: "rejected", reject_reason: "out_of_area", reject_note: "Outside Cairo")
      expect(described_class.call(request: request, user: reviewer, reason: "other").error).to eq(:not_pending)
      expect(described_class.call(request: submitted(phone: "01112345678"), user: reviewer, reason: "nope").error).to eq(:bad_reason)
    end
  end
end
