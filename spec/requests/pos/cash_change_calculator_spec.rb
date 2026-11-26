# frozen_string_literal: true

require "rails_helper"

# Cashiers type what the customer handed over to see the change. That box is a
# calculator only: it must never reach the server or change the stored payment.
RSpec.describe "Cash change calculator on the POS payment modal", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let!(:branch) { create(:location, company: company) }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:order) do
    o = create(:order, user: cashier, company: company, location: branch, status: "submitted", order_type: "pickup")
    create(:order_item, order: o, quantity: 1, unit_price_cents: 14_500)
    o.recalculate_totals!
    o
  end

  before do
    Current.company = company
    sign_in cashier
    open_drawer_for(cashier, location: branch)
  end

  it "shows the received box and change line inside the cash form, with no field name" do
    get pos_order_path(order)

    page = Nokogiri::HTML(response.body)
    calculator = page.at('[data-testid="cash-change-calculator"]')
    expect(calculator).to be_present

    received = calculator.at('input[data-payment-target="received"]')
    expect(received).to be_present
    expect(received["name"]).to be_nil

    cash_form = calculator.ancestors("form").first
    expect(cash_form.at('input[name="payment_method"]')["value"]).to eq("cash")
    expect(cash_form.at('input[name="amount_pounds"]')["data-payment-target"]).to include("cashAmount")
  end

  it "still records the cash amount, not what the customer handed over" do
    total = order.total_cents
    post pos_payments_path, params: { order_id: order.id, payment_method: "cash",
                                      amount_pounds: (total / 100.0).to_s }
    Current.company = company

    expect(order.reload.payments.sum(:amount_cents)).to eq(total)
  end
end
