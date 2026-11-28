# frozen_string_literal: true

require "rails_helper"

RSpec.describe "POS shift flow", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let!(:branch) { create(:location, company: company, name: "Main Branch") }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:manager) { create(:user, :manager, company: company, pin: "9999") }
  let!(:treasury) do
    Treasury.create!(
      company: company,
      name: "Front Register",
      treasury_type: "cash_drawer",
      balance_cents: 50_000,
      opening_balance_cents: 50_000
    )
  end

  before do
    Current.company = company
    cashier.update!(assigned_treasury: treasury)
    sign_in cashier
  end

  describe "GET /pos/shift" do
    it "shows the shift hub for a cashier" do
      get pos_shift_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("pos.shift.title"))
      expect(response.body).to include(I18n.t("pos.shift.tabs.shift"))
      expect(response.body).to include(I18n.t("pos.shift.tabs.orders"))
    end

    # The drawer session is the shift: no order is rung without one. Being
    # clocked in alone is not a window of orders.
    it "lists no orders while clocked in without a drawer" do
      ShiftLog.create!(
        user: cashier,
        clocked_in_at: 2.hours.ago,
        hourly_rate_cents: 1500,
        status: "active"
      )
      order = create(:order, user: cashier, company: company, location: branch, status: "completed",
        subtotal_cents: 1000, tax_cents: 0, total_cents: 1000, created_at: 1.hour.ago)
      create(:order_item, order: order, unit_price_cents: 1000)

      get pos_shift_path(tab: "orders", filter: "all")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("pos.shift.orders.no_shift"))
      expect(response.body).not_to include(pos_order_path(order, from: "shift"))
    end

    it "defaults to the open orders and hides finished ones; ?filter=all shows both" do
      CashDrawerSession.create!(user: cashier, treasury: treasury, location: branch,
        session_date: BusinessDay.today(location: branch), opening_float_cents: 0,
        status: "open", created_at: 2.hours.ago)
      done = create(:order, user: cashier, company: company, location: branch, status: "completed",
        subtotal_cents: 1000, tax_cents: 0, total_cents: 1000, created_at: 1.hour.ago)
      create(:order_item, order: done, unit_price_cents: 1000)
      open_order = create(:order, user: cashier, company: company, location: branch, status: "in_progress",
        subtotal_cents: 500, tax_cents: 0, total_cents: 500, created_at: 30.minutes.ago)
      create(:order_item, order: open_order, unit_price_cents: 500)

      get pos_shift_path(tab: "orders")
      expect(response.body).to include(pos_order_path(open_order, from: "shift"))
      expect(response.body).not_to include(pos_order_path(done, from: "shift"))

      get pos_shift_path(tab: "orders", filter: "all")
      expect(response.body).to include(pos_order_path(open_order, from: "shift"))
      expect(response.body).to include(pos_order_path(done, from: "shift"))
    end

    it "lists orders from an open drawer session" do
      CashDrawerSession.create!(
        user: cashier,
        treasury: treasury,
        location: branch,
        session_date: BusinessDay.today(location: branch),
        opening_float_cents: 10_000,
        status: "open",
        created_at: 1.hour.ago
      )
      order = create(:order, user: cashier, company: company, status: "submitted",
        subtotal_cents: 1500, tax_cents: 0, total_cents: 1500, created_at: 30.minutes.ago)
      create(:order_item, order: order, unit_price_cents: 1500)

      get pos_shift_path(tab: "orders")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(order.order_number)
    end

    it "lists today's orders when the cashier has no clock-in or drawer session" do
      order = create(:order, user: cashier, company: company, status: "completed",
        subtotal_cents: 2000, tax_cents: 0, total_cents: 2000, created_at: 2.hours.ago)
      create(:order_item, order: order, unit_price_cents: 2000)
      create(:payment, order: order, amount_cents: 2000)

      get pos_shift_path(tab: "orders")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(order.order_number)
    end
  end

  describe "opening and reconciling a drawer" do
    it "lets the cashier open, count, and reconcile their drawer" do
      post open_drawer_pos_shift_path, params: {
        opening_float: "100.00"
      }
      expect(response).to redirect_to(pos_shift_path)

      session = cashier.reload.open_cash_drawer_session(location: branch)
      expect(session).to be_present
      expect(session.location_id).to eq(branch.id)
      expect(session.session_date).to eq(BusinessDay.today(location: branch))
      expect(session.opening_float_cents).to eq(10_000)

      get count_pos_shift_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("pos.shift.sales_summary_title"))
      expect(response.body).to include(I18n.t("pos.shift.count_cash_heading"))

      patch reconcile_pos_shift_path, params: { counted_cash: "100.00" }
      expect(response).to redirect_to(pos_shift_path)

      session.reload
      expect(session.status).to eq("reconciled")
      expect(session.counted_cash_cents).to eq(10_000)
      expect(session.variance_cents).to eq(0)
    end

    it "closes a drawer over the branch limit and sends the details to owners and managers" do
      branch.update!(cash_variance_alert_cents: 20_000)
      manager
      post open_drawer_pos_shift_path, params: { opening_float: "100.00" }

      # 350 counted on a 100 float: 250 over, past the branch's 200 limit.
      expect do
        patch reconcile_pos_shift_path, params: { counted_cash: "350.00" }
      end.to change { Notification.where(recipient: manager).count }.by(1)
      expect(response).to redirect_to(pos_shift_path)

      drawer = cashier.reload.todays_cash_drawer_session(location: branch)
      expect(drawer.status).to eq("reconciled")
      expect(drawer.variance_cents).to eq(25_000)

      note = Notification.where(recipient: manager).last
      params = note.params["message_params"]
      expect(note.params["message_key"]).to eq("cash_variance")
      expect(params).to include(
        "variance_kind" => "over", "variance_cents" => 25_000, "counted_cents" => 35_000,
        "expected_cents" => 10_000, "threshold_cents" => 20_000, "branch" => "Main Branch",
        "cash_drawer_session_id" => drawer.id
      )
      expect(note.target_path).to eq(admin_accounting_cash_drawer_path(drawer))
      expect(ApplicationController.helpers.notification_message(note)).to include("Main Branch")
    end

    it "sends no alert when the over/short stays within the branch limit" do
      manager
      post open_drawer_pos_shift_path, params: { opening_float: "100.00" }

      # 125 over: under the 1,000 default.
      expect do
        patch reconcile_pos_shift_path, params: { counted_cash: "225.00" }
      end.not_to change(Notification, :count)
      expect(response).to redirect_to(pos_shift_path)
      expect(cashier.reload.todays_cash_drawer_session(location: branch).status).to eq("reconciled")
    end
  end
end
