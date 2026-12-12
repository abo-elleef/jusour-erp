# frozen_string_literal: true

require "rails_helper"

# The cashier's discount at the register: up to the company limit it goes
# straight on; above it the branch discount PIN is needed from everyone,
# owners and managers included. It follows the items while the order is unpaid
# and freezes once paid.
RSpec.describe Discounts::CashierDiscountService do
  let(:company) { create(:company) }
  let(:branch) { create(:location, company: company).tap { |l| l.update!(discount_pin: "246810") } }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:order) { create(:order, user: cashier, company: company, location: branch) }
  let(:item) { create(:menu_item, company: company) }

  before do
    Current.company = company
    Setting.set("pos_discount_enabled", true)
    Setting.set("pos_discount_max_percent", "20")
    create(:order_item, order: order, menu_item: item, quantity: 2, unit_price_cents: 5000) # 100.00
    order.recalculate_totals!
  end

  def apply(**args)
    described_class.apply(order: order, user: cashier, reason: "regular", **args)
  end

  it "takes a percentage within the limit off without a PIN" do
    apply(discount_type: "percentage", value: "10")

    order.reload
    expect(order.discount_cents).to eq(1000)
    expect(order.total_cents).to eq(9000)
    cd = order.cashier_discount
    expect(cd).to have_attributes(percent: 10, applied_by: cashier, reason: "regular", pin_approved: false)
    expect(order.discount_label).to eq("#{I18n.t('order.labels.discount')} (10%)")
    expect(AuditLogEntry.where(record_id: order.id, action: "order.discount")).to exist
  end

  it "takes an amount within the limit off, counted as its share of the items" do
    apply(discount_type: "fixed_amount", value: "٢٠") # Arabic digits: 20.00 = exactly 20%

    expect(order.reload.discount_cents).to eq(2000)
    expect(order.cashier_discount.pin_approved).to be(false)
  end

  it "needs the branch discount PIN above the limit" do
    expect { apply(discount_type: "percentage", value: "25") }
      .to raise_error(described_class::Error, I18n.t("pos.discount.errors.pin_required", limit: "20"))
    expect { apply(discount_type: "percentage", value: "25", pin: "111111") }
      .to raise_error(described_class::Error, I18n.t("pos.discount.errors.wrong_pin"))
    expect(order.reload.discount_cents).to eq(0)

    apply(discount_type: "percentage", value: "25", pin: "246810")

    expect(order.reload.discount_cents).to eq(2500)
    expect(order.cashier_discount.pin_approved).to be(true)
    expect(AuditLogEntry.where(record_id: order.id, action: "order.discount_with_pin")).to exist
  end

  it "refuses every discount while the switch is off, and keeps one already given" do
    apply(discount_type: "percentage", value: "10")
    Setting.set("pos_discount_enabled", false)

    expect { apply(discount_type: "percentage", value: "5") }
      .to raise_error(described_class::Error, I18n.t("pos.discount.errors.disabled"))
    expect(order.reload.cashier_discount.percent).to eq(10)
  end

  it "is off for a company that never turned it on" do
    CompanySetting.current.update_columns(pos_discount_enabled: false)

    expect(Setting.pos_discount_enabled?).to be(false)
  end

  it "refuses above the limit when the branch has no discount PIN" do
    branch.update_columns(discount_pin_digest: nil)

    expect { apply(discount_type: "fixed_amount", value: "30", pin: "246810") }
      .to raise_error(described_class::Error, I18n.t("pos.discount.errors.pin_not_set"))
  end

  it "needs the PIN from owners and managers too" do
    owner = create(:user, company: company, role: "owner")
    manager = create(:user, company: company, role: "manager")

    [owner, manager].each do |user|
      expect { described_class.apply(order: order, user: user, discount_type: "percentage", value: "50") }
        .to raise_error(described_class::Error, I18n.t("pos.discount.errors.pin_required", limit: "20"))
    end

    described_class.apply(order: order, user: owner, discount_type: "percentage", value: "50", pin: "246810")
    expect(order.reload.discount_cents).to eq(5000)
    expect(order.cashier_discount.pin_approved).to be(true)
  end

  it "needs the PIN for any discount when the limit is 0" do
    Setting.set("pos_discount_max_percent", "0")

    expect { apply(discount_type: "percentage", value: "1") }.to raise_error(described_class::Error)
  end

  it "refuses more than 100% or more than the items" do
    expect { apply(discount_type: "percentage", value: "101", pin: "246810") }
      .to raise_error(described_class::Error, I18n.t("pos.discount.errors.percent_too_high"))
    expect { apply(discount_type: "fixed_amount", value: "100.01", pin: "246810") }
      .to raise_error(described_class::Error, I18n.t("pos.discount.errors.amount_too_high"))
    expect { apply(discount_type: "percentage", value: "0") }
      .to raise_error(described_class::Error, I18n.t("pos.discount.errors.value_invalid"))
  end

  it "replaces the earlier discount and can be removed" do
    apply(discount_type: "percentage", value: "10")
    apply(discount_type: "fixed_amount", value: "5")

    expect(order.reload.order_discounts.cashier.count).to eq(1)
    expect(order.discount_cents).to eq(500)

    described_class.remove(order: order, user: cashier)

    expect(order.reload.discount_cents).to eq(0)
    expect(order.total_cents).to eq(10_000)
  end

  describe "while the order is open" do
    it "keeps a percentage in step with the items" do
      apply(discount_type: "percentage", value: "10")
      create(:order_item, order: order, menu_item: item, quantity: 1, unit_price_cents: 5000)
      order.recalculate_totals!

      expect(order.reload.discount_cents).to eq(1500)
    end

    it "caps an amount given without the PIN at the limit when items come off, and restores it when they return" do
      apply(discount_type: "fixed_amount", value: "20") # 20% of 100.00
      line = order.order_items.first
      line.update!(quantity: 1) # items now 50.00: 20.00 would be 40%
      order.recalculate_totals!
      expect(order.reload.discount_cents).to eq(1000) # held at 20%

      line.update!(quantity: 2)
      order.recalculate_totals!
      expect(order.reload.discount_cents).to eq(2000)
    end

    it "never lets a PIN-approved amount exceed the items" do
      apply(discount_type: "fixed_amount", value: "80", pin: "246810")
      order.order_items.first.update!(quantity: 1)
      order.recalculate_totals!

      expect(order.reload.discount_cents).to eq(5000)
      expect(order.total_cents).to eq(0)
    end
  end

  it "cannot change once money reached the order" do
    apply(discount_type: "percentage", value: "10")
    create(:payment, order: order, amount_cents: 9000)

    expect { apply(discount_type: "percentage", value: "5") }
      .to raise_error(described_class::Error, I18n.t("pos.discount.errors.not_editable"))
    expect { described_class.remove(order: order, user: cashier) }.to raise_error(described_class::Error)

    order.order_items.first.update!(quantity: 3)
    order.recalculate_totals!
    expect(order.reload.discount_cents).to eq(1000) # frozen, not 15.00
  end

  it "takes tax on what is left after the discount" do
    TaxRate.create!(company: company, name: "VAT", rate: 0.14, tax_category: "food", active: true)
    apply(discount_type: "percentage", value: "10")

    order.reload
    expect(order.tax_cents).to eq(1260) # 14% of 90.00, not of 100.00
    expect(order.total_cents).to eq(9000 + 1260)
  end
end
