# frozen_string_literal: true

require "rails_helper"

# At a branch with blind_drawer_close, a cashier must not learn what the drawer
# should hold until it is closed. The amounts are odd on purpose, so finding one
# anywhere in the page means it leaked.
RSpec.describe "Blind drawer close", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let!(:branch) { create(:location, company: company, name: "Main Branch", blind_drawer_close: true) }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:viewer) { cashier }
  let!(:drawer) { open_drawer_for(viewer, location: branch) }

  # Float 100.00; cash 123.45 + 200.02 = 323.47 (expected 423.47); InstaPay 77.31;
  # all sales 400.78.
  let(:totals) { %w[423.47 323.47 400.78] }
  let(:wallet_total) { "77.31" }

  before do
    Current.company = company
    drawer.update!(opening_float_cents: 10_000)
    sell(12_345, "cash")
    sell(20_002, "cash")
    sell(4_000, "instapay")
    sell(3_731, "instapay")
    sign_in viewer
  end

  def sell(cents, method)
    order = create(:order, user: viewer, company: company, location: branch, status: "completed",
                   subtotal_cents: cents, tax_cents: 0, total_cents: cents)
    create(:order_item, order: order, unit_price_cents: cents)
    order.update_columns(subtotal_cents: cents, tax_cents: 0, total_cents: cents)
    create(:payment, order: order, payment_method: method, amount_cents: cents, status: "completed",
           cash_drawer_session: drawer)
  end

  def expect_no_totals
    expect(response).to have_http_status(:ok)
    (totals + [wallet_total]).each { |amount| expect(response.body).not_to include(amount) }
  end

  it "hides every total on My Shift, whatever the filter, and keeps each order's amount" do
    get pos_shift_path(tab: "orders", filter: "all")
    expect_no_totals
    expect(response.body).not_to include(I18n.t("pos.shift.orders.expected_title"))
    expect(response.body).not_to include("shift-orders-total")
    expect(response.body).to include("123.45", "200.02")

    get pos_shift_path(tab: "orders", filter: "all", payment_method: "cash")
    expect_no_totals

    get pos_shift_path(tab: "shift")
    expect_no_totals
  end

  it "hides the figures on the count page and asks to confirm the count" do
    get count_pos_shift_path
    expect_no_totals
    expect(response.body).not_to include(I18n.t("pos.shift.sales_summary_title"))
    expect(response.body).to include("data-cash-count-confirm-value=\"#{I18n.t('pos.shift.blind_close_confirm', amount: '__AMOUNT__')}\"")
  end

  it "shows the result on the shift tab once closed, and still no totals on the orders tab" do
    patch reconcile_pos_shift_path, params: { counted_cash: "400.00" }
    expect(response).to redirect_to(pos_shift_path)
    expect(drawer.reload).to have_attributes(status: "reconciled", expected_cash_cents: 42_347, variance_cents: -2_347)

    get pos_shift_path
    expect(response.body).to include(*totals, wallet_total, "23.47")

    get pos_shift_path(tab: "orders", filter: "all")
    expect_no_totals
    expect(response.body).not_to include("shift-orders-total")
    expect(response.body).to include("123.45")
  end

  it "shows the figures as before where the setting is off" do
    branch.update!(blind_drawer_close: false)

    get count_pos_shift_path
    expect(response.body).to include(*totals, wallet_total)
    expect(response.body).to include('data-cash-count-confirm-value=""')

    get pos_shift_path(tab: "orders", filter: "all")
    expect(response.body).to include("423.47", "shift-orders-total")
  end

  context "when the drawer belongs to someone who can close the day" do
    let(:viewer) { create(:user, :manager, company: company) }

    it "still shows the figures" do
      get count_pos_shift_path
      expect(response.body).to include(*totals, wallet_total)

      get pos_shift_path(tab: "orders", filter: "all")
      expect(response.body).to include("423.47", "shift-orders-total")
    end
  end
end
