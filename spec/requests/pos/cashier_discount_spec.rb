# frozen_string_literal: true

require "rails_helper"

# The cashier's discount from the register and the order page, the settings
# that control it, and where it shows afterwards (admin order, the report).
RSpec.describe "POS cashier discount", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let!(:branch) { create(:location, company: company, name: "Main Branch").tap { |l| l.update!(discount_pin: "246810") } }
  let(:cashier) { create(:user, company: company, role: "cashier", name: "Sara Cashier") }
  let(:owner) { create(:user, company: company, role: "owner") }
  let(:menu_item) { create(:menu_item, company: company, base_price_cents: 10_000) }

  before do
    Current.company = company
    Setting.set("pos_discount_enabled", true)
    Setting.set("pos_discount_max_percent", "20")
    allow_any_instance_of(MenuItem).to receive(:available_at_location?).and_return(true)
  end

  def start_order
    open_drawer_for(cashier, location: branch)
    sign_in cashier
    get pos_path
    post pos_order_items_path(menu_item_id: menu_item.id), as: :turbo_stream
    Order.find(session[:current_order_id])
  end

  it "shows the Discount button in the register and applies a discount within the limit" do
    order = start_order
    get pos_path
    expect(response.body).to include(%(data-testid="cashier-discount-open"))
    expect(response.body).to include(discount_pos_order_path(order))

    patch discount_pos_order_path(order), params: { discount_type: "percentage", value: "15", reason: "Regular" },
                                          headers: { "HTTP_REFERER" => pos_url }

    expect(response).to redirect_to(pos_url)
    expect(flash[:notice]).to eq(I18n.t("flash.pos.discount_applied"))
    expect(order.reload.discount_cents).to eq(1500)
    get pos_path
    expect(response.body).to include("#{I18n.t('order.labels.discount')} (15%)")
    expect(response.body).to include(%(data-testid="cashier-discount-remove"))
  end

  it "refuses above the limit without the branch PIN, and accepts it with the PIN" do
    order = start_order

    patch discount_pos_order_path(order), params: { discount_type: "percentage", value: "30" }
    expect(flash[:alert]).to eq(I18n.t("pos.discount.errors.pin_required", limit: "20"))
    expect(order.reload.discount_cents).to eq(0)

    patch discount_pos_order_path(order), params: { discount_type: "percentage", value: "30", pin: "246810" }
    expect(order.reload.discount_cents).to eq(3000)
  end

  it "asks the owner for the branch PIN above the limit too" do
    sign_in owner
    open_drawer_for(owner, location: branch)
    get pos_path
    post pos_order_items_path(menu_item_id: menu_item.id), as: :turbo_stream
    order = Order.find(session[:current_order_id])

    patch discount_pos_order_path(order), params: { discount_type: "percentage", value: "30" }
    expect(flash[:alert]).to eq(I18n.t("pos.discount.errors.pin_required", limit: "20"))
    expect(order.reload.discount_cents).to eq(0)

    patch discount_pos_order_path(order), params: { discount_type: "percentage", value: "30", pin: "246810" }
    expect(order.reload.discount_cents).to eq(3000)
  end

  it "removes the discount" do
    order = start_order
    patch discount_pos_order_path(order), params: { discount_type: "fixed_amount", value: "10" }

    delete discount_pos_order_path(order)

    expect(flash[:notice]).to eq(I18n.t("flash.pos.discount_removed"))
    expect(order.reload.discount_cents).to eq(0)
  end

  it "shows who gave it, how and why on the admin order page, and prints it on the receipt" do
    order = start_order
    patch discount_pos_order_path(order), params: { discount_type: "percentage", value: "30", pin: "246810", reason: "Staff meal" }

    sign_in owner
    get admin_order_path(order)

    expect(response.body).to include(%(data-testid="order-cashier-discount"))
    expect(response.body).to include("Sara Cashier")
    expect(response.body).to include("Staff meal")
    expect(response.body).to include(I18n.t("admin.orders.discount.above_limit"))

    expect(order.reload.discount_label("printing.receipt.discount")).to eq("#{I18n.t('printing.receipt.discount')} (30%)")
    get receipt_admin_order_path(order)
    expect(response.body).to include("#{I18n.t('printing.receipt.discount')} (30%)")
  end

  it "has no Discount button once the order is paid" do
    order = start_order
    create(:payment, order: order, amount_cents: 10_000)

    get pos_order_path(order)

    expect(response.body).not_to include(%(data-testid="cashier-discount-open"))
  end

  it "hides the Discount button and refuses a discount while the switch is off" do
    order = start_order
    Current.company = company
    Setting.set("pos_discount_enabled", false)

    get pos_order_path(order)
    expect(response.body).not_to include(%(data-testid="cashier-discount-open"))

    patch discount_pos_order_path(order), params: { discount_type: "percentage", value: "10" }
    expect(order.reload.discount_cents).to eq(0)
    expect(flash[:alert]).to eq(I18n.t("pos.discount.errors.disabled"))
  end

  describe "settings" do
    before { sign_in owner }

    it "saves the rounding direction and ignores an unknown one" do
      patch admin_settings_path, params: { pos_discount_rounding_direction: "up" }
      Current.company = company
      expect(Setting.pos_discount_rounding_direction).to eq("up")

      patch admin_settings_path, params: { pos_discount_rounding_direction: "sideways" }
      Current.company = company
      expect(Setting.pos_discount_rounding_direction).to eq("up")
    end

    it "starts off and turns the cashier discount on and off" do
      Setting.set("pos_discount_enabled", false)
      get admin_settings_path
      expect(response.body).to include(I18n.t("settings.pos_discount.enabled"))

      patch admin_settings_path, params: { pos_discount_enabled: "1" }
      Current.company = company
      expect(Setting.pos_discount_enabled?).to be(true)

      patch admin_settings_path, params: { pos_discount_enabled: "0" }
      Current.company = company
      expect(Setting.pos_discount_enabled?).to be(false)
    end

    it "saves the company-wide limit, clamped to 0–100" do
      patch admin_settings_path, params: { pos_discount_max_percent: "١٢٫٥" }
      Current.company = company
      expect(Setting.pos_discount_max_percent).to eq(12.5)

      patch admin_settings_path, params: { pos_discount_max_percent: "150" }
      Current.company = company
      expect(Setting.pos_discount_max_percent).to eq(100)
    end

    it "sets the branch discount PIN (six digits) from the branch form" do
      expect(branch.update(discount_pin: "123")).to be(false)
      expect(branch.errors[:discount_pin]).to be_present

      patch admin_location_path(branch), params: { location: { discount_pin: "135791" } }

      expect(branch.reload.verify_discount_pin("135791")).to be(true)
    end
  end

  describe "the Cashier discounts report" do
    it "lists each discounted order and totals per cashier" do
      order = start_order
      patch discount_pos_order_path(order), params: { discount_type: "fixed_amount", value: "25", pin: "246810", reason: "Complaint" }
      order.reload.update_columns(status: "completed", business_date: Date.current, placed_at: Time.current)

      sign_in owner
      get admin_accounting_pos_discounts_path(start_date: Date.current, end_date: Date.current)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(data-testid="pos-discount-row"))
      expect(response.body).to include("Complaint")
      expect(response.body).to include("25.0%")

      get admin_accounting_pos_discounts_path(start_date: Date.current, end_date: Date.current, group: "cashiers")
      expect(response.body).to include(%(data-testid="pos-discount-cashier-row"))
      expect(response.body).to include("Sara Cashier")

      get admin_accounting_pos_discounts_path(start_date: Date.current, end_date: Date.current, format: :csv)
      expect(response.body).to include("Complaint")
    end
  end
end
