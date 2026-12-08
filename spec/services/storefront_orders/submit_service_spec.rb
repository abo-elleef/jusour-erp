# frozen_string_literal: true

require "rails_helper"

RSpec.describe StorefrontOrders::SubmitService do
  include_context "storefront orders setup"

  def submit(**overrides)
    described_class.call(storefront: storefront, params: order_params(**overrides), ip: "1.2.3.4", user_agent: "rspec")
  end

  it "prices the basket on the server and saves a pending request" do
    result = submit(items: [{ listing_id: mirror.id, quantity: 2, unit_price_cents: 1 }, { listing_id: gloves.id, quantity: 1 }])

    expect(result).to be_ok
    request = result.request
    expect(request).to have_attributes(status: "pending_review", fulfillment: "pickup", payment_choice: "cash",
                                       phone: "01012345678", subtotal_cents: 18_900, total_cents: 18_900, location: branch)
    expect(request.lines.map { |l| [l["name"], l["quantity"], l["unit_price_cents"]] })
      .to eq([["Mouth mirror", 2, 4_500], ["Nitrile gloves", 1, 9_900]])
    expect(request.customer).to be_nil
    expect(Customer.count).to eq(0)
    expect(CustomerInvoice.count).to eq(0)
  end

  it "adds the area's fee and courier for delivery" do
    result = submit(fulfillment: "delivery", delivery_area_id: area.id, address: "12 Merghany St",
                    payment_choice: "cash_on_delivery")

    expect(result.request).to have_attributes(delivery_fee_cents: 5_000, total_cents: 23_900, shipping_company: courier,
                                              address: "12 Merghany St", payment_choice: "cash_on_delivery")
  end

  it "only offers cash that fits how the goods travel" do
    expect(submit(payment_choice: "cash_on_delivery").error).to eq(:bad_payment)
    expect(submit(fulfillment: "delivery", delivery_area_id: area.id, address: "x", payment_choice: "cash").error)
      .to eq(:bad_payment)
  end

  it "skips areas without a courier" do
    area.update!(shipping_company: nil)
    expect(submit(fulfillment: "delivery", delivery_area_id: area.id, address: "x",
                  payment_choice: "cash_on_delivery").error).to eq(:missing_area)
  end

  it "needs the proof photo when the transfer method asks for it" do
    expect(submit(payment_choice: "method", sales_payment_method_id: instapay.id).error).to eq(:missing_proof)

    result = submit(payment_choice: "method", sales_payment_method_id: instapay.id, payment_proof_image: proof_upload)
    expect(result).to be_ok
    expect(result.request.sales_payment_method).to eq(instapay)
    expect(result.request.payment_proof_image).to be_attached
  end

  it "notifies the web rep, and the method's approvers when a proof came in" do
    approver = create(:user, company: company)
    Sales::PaymentMethodApprover.create!(sales_payment_method: instapay, user: approver)

    expect { submit(payment_choice: "method", sales_payment_method_id: instapay.id, payment_proof_image: proof_upload) }
      .to change(Notification, :count).by(2)
    expect(Notification.find_by(recipient: web_rep).params["message_key"]).to eq("storefront_order_received")
    expect(Notification.find_by(recipient: approver).params["message_key"]).to eq("storefront_order_proof_received")
  end

  it "refuses spam and closed storefronts" do
    expect(submit(website: "http://spam").error).to eq(:spam)
    expect(submit(started_at: StorefrontOrders::SubmitService.page_stamp).error).to eq(:spam)
    expect(submit(accept_terms: "0").error).to eq(:terms_not_accepted)
    expect(submit(phone: "123").error).to eq(:invalid_phone)

    expect(submit(location_id: nil).error).to eq(:missing_branch)

    branch.update!(storefront_orders_enabled: false)
    expect(submit.error).to eq(:closed)
    branch.update!(storefront_orders_enabled: true)

    storefront.update!(orders_enabled: false)
    expect(submit.error).to eq(:closed)
  end

  it "refuses products without a price or off the site" do
    mirror.ingredient.update!(selling_price_cents: 0)
    expect(submit.error).to eq(:bad_items)

    expect(submit(items: [{ listing_id: gloves.id, quantity: "1.5" }]).error).to eq(:bad_items)
  end

  it "limits pending orders per phone" do
    3.times { expect(submit).to be_ok }
    expect(submit.error).to eq(:too_many_pending)
  end

  it "refuses a blocked customer" do
    create(:customer, company: company, phone: "01012345678", blocked_at: Time.current)
    expect(submit.error).to eq(:blocked)
  end
end
