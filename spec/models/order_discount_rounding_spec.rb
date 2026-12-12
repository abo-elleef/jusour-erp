# frozen_string_literal: true

require "rails_helper"

# A discounted POS order's total is rounded down to the company's step, in the
# customer's favour: 25% off 130.00 is 97.50, rounded to 95.00. The difference
# joins the cashier discount, and the percentage shown is what really came off.
# Orders without a cashier discount are never rounded.
RSpec.describe Order, "rounding a discounted total" do
  let(:company) { create(:company) }
  let(:branch) { create(:location, company: company).tap { |l| l.update!(discount_pin: "246810") } }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:order) { create(:order, user: cashier, company: company, location: branch) }
  let(:item) { create(:menu_item, company: company, tax_category: "food") }
  let!(:line) { create(:order_item, order: order, menu_item: item, quantity: 1, unit_price_cents: 13_000) }

  before do
    Current.company = company
    Setting.set("pos_discount_enabled", true)
    Setting.set("pos_discount_max_percent", "50")
    Setting.set("pos_discount_rounding_cents", 500)
    order.recalculate_totals!
  end

  def discount(type, value)
    Discounts::CashierDiscountService.apply(order: order, user: cashier, discount_type: type, value: value)
    order.reload
  end

  it "rounds 97.50 down to 95.00 and shows the larger percentage" do
    discount("percentage", "25")

    expect(order.total_cents).to eq(9_500)
    expect(order.discount_cents).to eq(3_500)
    expect(order.cashier_discount).to have_attributes(amount_cents: 3_500, rounding_cents: 250)
    expect(order.discount_label).to eq("#{I18n.t('order.labels.discount')} (26.9%)")
  end

  it "rounds an amount discount the same way" do
    discount("fixed_amount", "12") # 118.00 -> 115.00

    expect(order.total_cents).to eq(11_500)
    expect(order.cashier_discount).to have_attributes(amount_cents: 1_500, rounding_cents: 300)
  end

  it "leaves a total already on the step alone" do
    discount("percentage", "50") # 65.00

    expect(order.total_cents).to eq(6_500)
    expect(order.cashier_discount.rounding_cents).to eq(0)
    expect(order.discount_label).to eq("#{I18n.t('order.labels.discount')} (50%)")
  end

  it "never rounds an order without a cashier discount" do
    line.update!(unit_price_cents: 11_300)
    order.recalculate_totals!

    expect(order.reload.total_cents).to eq(11_300)
  end

  it "is off at a step of 0" do
    Setting.set("pos_discount_rounding_cents", 0)
    discount("percentage", "25")

    expect(order.total_cents).to eq(9_750)
    expect(order.cashier_discount.rounding_cents).to eq(0)
  end

  it "works the rounding out again when the items change" do
    discount("percentage", "25")
    line.update!(quantity: 2) # 260.00 - 65.00 = 195.00, already on the step
    order.recalculate_totals!
    order.reload

    expect(order.total_cents).to eq(19_500)
    expect(order.cashier_discount).to have_attributes(amount_cents: 6_500, rounding_cents: 0)
  end

  # 117.00 + 14% tax = 133.38, aimed at 130.00. Tax follows the discount in
  # whole cents, so no discount gives exactly 130.00 (15.96 -> 130.01,
  # 15.97 -> 129.99): it settles on the customer's side of the step.
  it "with tax taken after the discount, settles at or just under the step" do
    TaxRate.create!(name: "VAT", rate: 0.14, tax_category: "food", active: true)
    discount("percentage", "10")

    expect(order.total_cents).to eq(12_999)
    expect(order.total_cents).to eq(order.subtotal_cents - order.discount_cents + order.tax_cents)
  end

  it "rounds a delivery order's whole total, fee included" do
    order.update!(order_type: "delivery", delivery_fee_cents: 1_250)
    discount("percentage", "25") # 97.50 + 12.50 = 110.00, already on the step

    expect(order.total_cents).to eq(11_000)
    expect(order.cashier_discount.rounding_cents).to eq(0)
  end

  it "keeps the paid total once money reaches the order" do
    discount("percentage", "25")
    create(:payment, order: order, company: company, amount_cents: 9_500, status: "completed", payment_method: "cash")
    Setting.set("pos_discount_rounding_cents", 0)
    order.recalculate_totals!

    expect(order.reload.total_cents).to eq(9_500)
  end

  describe "rounding direction" do
    it "goes up in the company's favour, shrinking the discount and the percentage" do
      Setting.set("pos_discount_rounding_direction", "up")
      discount("percentage", "25") # 97.50 -> 100.00

      expect(order.total_cents).to eq(10_000)
      expect(order.cashier_discount).to have_attributes(amount_cents: 3_000, rounding_cents: -250)
      expect(order.discount_label).to eq("#{I18n.t('order.labels.discount')} (23.1%)")
    end

    it "never takes the discount below nothing when going up" do
      Setting.set("pos_discount_rounding_direction", "up")
      discount("percentage", "1") # 128.70 -> 130.00, the whole 1.30 is given back

      expect(order.total_cents).to eq(13_000)
      expect(order.cashier_discount).to have_attributes(amount_cents: 0, rounding_cents: -130)
      expect(order.discount_label).to eq(I18n.t("order.labels.discount"))
    end

    it "goes to the nearest step, a tie going to the customer" do
      Setting.set("pos_discount_rounding_direction", "nearest")

      discount("fixed_amount", "11") # 119.00 -> 120.00
      expect(order.total_cents).to eq(12_000)
      expect(order.cashier_discount.rounding_cents).to eq(-100)

      discount("fixed_amount", "13") # 117.00 -> 115.00
      expect(order.total_cents).to eq(11_500)
      expect(order.cashier_discount.rounding_cents).to eq(200)

      discount("percentage", "25") # 97.50, halfway -> 95.00
      expect(order.total_cents).to eq(9_500)
    end

    it "falls back to down for an unknown direction" do
      CompanySetting.current.update_columns(pos_discount_rounding_direction: "sideways")

      expect(Setting.pos_discount_rounding_direction).to eq("down")
    end
  end
end
