# frozen_string_literal: true

require "rails_helper"

# The guest links an order to their phone from the online receipt, reached by
# the QR on the printed receipt (ReceiptsController#claim, Orders::ClaimReceiptService).
# Anonymous; no code is sent to the phone, so it is one claim per receipt, only
# while the order has no customer and within Order::RECEIPT_CLAIM_WINDOW.
RSpec.describe "Claiming an order from the receipt", type: :request do
  let(:company) { create(:company) }
  let(:branch) { create(:location, company: company, receipt_claim_qr: true) }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:order) do
    create(:order, user: cashier, company: company, location: branch, order_type: "pickup",
                   status: "completed", subtotal_cents: 5000, total_cents: 5000, placed_at: 1.hour.ago)
  end

  before { Current.company = company }

  def claim!(**params)
    post receipt_claim_path(token: order.receipt_token), params: params
    Current.company = company
  end

  it "offers the claim form on the online receipt" do
    get receipt_path(token: order.receipt_token)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('data-testid="receipt-claim"')
  end

  it "links a new customer, awards the points, and shows only the last digits" do
    expect { claim!(phone: "0100 777-8889", name: "Mona") }.to change(Customer, :count).by(1)

    order.reload
    expect(order.customer.phone).to eq("01007778889")
    expect(order.customer.name).to eq("Mona")
    expect(order.customer_claimed_at).to be_present
    expect(order.customer.loyalty_points).to eq(50)
    expect(response).to redirect_to(receipt_path(token: order.receipt_token))

    follow_redirect!
    expect(response.body).to include('data-testid="receipt-claimed"')
    expect(response.body).to include("889")
    expect(response.body).not_to include("01007778889")
    expect(response.body).to match(/receipt-claim-order-points">50</)
    expect(response.body).to match(/receipt-claim-balance">50</)
  end

  it "links an existing customer without renaming them, and shows their balance once only" do
    known = create(:customer, company: company, name: "Hassan Ali", phone: "01007778889", loyalty_points: 400)

    expect { claim!(phone: "01007778889", name: "Someone else") }.not_to change(Customer, :count)

    expect(order.reload.customer).to eq(known)
    expect(known.reload.name).to eq("Hassan Ali")
    follow_redirect!
    expect(response.body).not_to include("Hassan")
    expect(response.body).to match(/receipt-claim-balance">450</)

    get receipt_path(token: order.receipt_token)
    expect(response.body).not_to include("450")
  end

  it "waits for completion to add points to an order still open" do
    order.update_columns(status: "ready")
    claim!(phone: "01007778889")
    expect(order.reload.customer).to be_present
    expect(LoyaltyTransaction.where(order: order).count).to eq(0)
    follow_redirect!
    expect(response.body).to include(I18n.t("receipts.claim.points_later", locale: company.locale))
    expect(response.body).to match(/receipt-claim-order-points">50</)
    expect(response.body).to match(/receipt-claim-balance">0</)
  end

  it "allows one claim only" do
    claim!(phone: "01007778889")
    claim!(phone: "01112223334")
    expect(order.reload.customer.phone).to eq("01007778889")
    expect(flash[:alert]).to eq(I18n.t("receipts.claim.errors.unavailable", locale: company.locale))
    follow_redirect!
    expect(response.body).to include('data-testid="receipt-claim-refused"')
  end

  it "refuses a phone that is not a full number, and never takes a customer id" do
    other = create(:customer, company: company, phone: "01009990000")
    claim!(phone: "0100", name: "Mona", customer_id: other.id)
    expect(order.reload.customer).to be_nil
    expect(flash[:alert]).to eq(I18n.t("receipts.claim.errors.phone", locale: company.locale))

    follow_redirect!
    expect(response.body).to include('value="0100"')
    expect(response.body).to include('value="Mona"')
  end

  it "closes after seven days" do
    order.update_columns(placed_at: 8.days.ago)
    claim!(phone: "01007778889")
    expect(order.reload.customer).to be_nil

    get receipt_path(token: order.receipt_token)
    expect(response.body).to include('data-testid="receipt-claim-expired"')
    expect(response.body).not_to include('data-testid="receipt-claim"')
  end

  it "still works after the drawer that took the money is closed" do
    drawer = open_drawer_for(cashier, location: branch)
    create(:payment, order: order, amount_cents: 5000, cash_drawer_session: drawer)
    drawer.update_columns(status: "closed")
    expect(order.customer_linkable?).to be(false) # the cashier could not link it any more

    claim!(phone: "01007778889")
    expect(order.reload.customer).to be_present
  end

  it "is not offered at a branch that has not turned it on, nor on cancelled orders" do
    branch.update!(receipt_claim_qr: false)
    claim!(phone: "01007778889")
    expect(order.reload.customer).to be_nil

    branch.update!(receipt_claim_qr: true)
    order.update_columns(status: "cancelled")
    get receipt_path(token: order.receipt_token)
    expect(response.body).not_to include('data-testid="receipt-claim"')
  end

  it "shows the receipt in the restaurant's language" do
    company.update!(locale: "ar")
    get receipt_path(token: order.receipt_token)
    expect(response.body).to include('dir="rtl"')
    expect(response.body).to include(I18n.t("receipts.claim.title", locale: :ar))
  end

  it "is 404 for an unknown token" do
    get receipt_path(token: "nope")
    expect(response).to have_http_status(:not_found)
  end
end
