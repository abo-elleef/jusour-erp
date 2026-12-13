# frozen_string_literal: true

require "rails_helper"

RSpec.describe Orders::SyncOfflineOrderService do
  include ActiveJob::TestHelper

  let(:company) { create(:company) }
  let(:branch) { create(:location, company: company) }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:other_cashier) { create(:user, company: company, role: "cashier", email: "other@example.com") }
  let(:category) { create(:category, company: company) }
  let(:burger) { create(:menu_item, company: company, category: category, name: "Burger", base_price_cents: 1000) }
  let(:cheese) do
    group = ModifierGroup.create!(company: company, name: "Extras")
    Modifier.create!(company: company, modifier_group: group, name: "Cheese", price_adjustment_cents: 200)
  end
  let(:uuid) { SecureRandom.uuid }

  before do
    Current.company = company
    TaxRate.create!(company: company, name: "VAT", rate: 0.14, tax_category: "food", active: true)
  end

  def payload(overrides = {})
    {
      client_uuid: uuid,
      offline_number: "OFF-7",
      created_at: 10.minutes.ago.iso8601,
      user_id: cashier.id,
      location_id: branch.id,
      order_type: "pickup",
      tendered_cents: 5000,
      items: [
        {
          menu_item_id: burger.id,
          quantity: 2,
          unit_price_cents: 1000,
          notes: "no onions",
          modifiers: [{ id: cheese.id, name: "Cheese", price_adjustment_cents: 200 }]
        }
      ]
    }.merge(overrides)
  end

  it "records what the offline upsell popup showed and what was taken" do
    fries = create(:menu_item, company: company, category: category, name: "Fries", base_price_cents: 1500)
    taken = UpsellRule.create!(company: company, menu_item: burger)
    skipped = UpsellRule.create!(company: company, menu_item: fries)

    order = described_class.call(user: cashier, payload: payload(
      upsell: { shown: [taken.id, skipped.id], accepted: [taken.id] }
    )).order

    expect(order.upsell_offered_at).to be_present
    events = order.upsell_events.index_by(&:upsell_rule_id)
    expect(events[taken.id]).to have_attributes(user_id: cashier.id, location_id: branch.id, price_cents: 1000)
    expect(events[taken.id].accepted_at).to be_present
    expect(events[skipped.id].accepted_at).to be_nil
  end

  it "creates a paid, submitted order with its lines and modifiers" do
    result = described_class.call(user: cashier, payload: payload)

    expect(result).to be_success
    order = result.order
    expect(order.client_uuid).to eq(uuid)
    expect(order.offline_number).to eq("OFF-7")
    expect(order.source).to eq("offline")
    expect(order.status).to eq("submitted")
    expect(order.order_number).to be_present
    expect(order.placed_at).to be_present
    expect(order.order_items.first.quantity).to eq(2)
    expect(order.order_items.first.order_item_modifiers.map(&:name)).to eq(["Cheese"])
    # (1000 + 200) × 2 = 2400, + 14% tax rounded per line = 336
    expect(order.subtotal_cents).to eq(2400)
    expect(order.tax_cents).to eq(336)
    expect(order.total_cents).to eq(2736)
    expect(order.payments.sole.amount_cents).to eq(5000)
    expect(order).to be_fully_paid
  end

  it "keeps the time the order was really rung up" do
    stamp = 25.minutes.ago.change(usec: 0)
    order = described_class.call(user: cashier, payload: payload(created_at: stamp.iso8601)).order

    expect(order.created_at).to eq(stamp)
    expect(order.payments.sole.created_at).to eq(stamp)
    # Placed when the till rang it up, not when the sync arrived: sales count on that day.
    expect(order.placed_at).to eq(stamp)
  end

  it "ignores a clock that is in the future or absurdly old" do
    future = described_class.call(user: cashier, payload: payload(created_at: 2.days.from_now.iso8601)).order
    expect(future.created_at).to be_within(1.minute).of(Time.current)

    old = described_class.call(user: cashier, payload: payload(client_uuid: SecureRandom.uuid, created_at: 30.days.ago.iso8601)).order
    expect(old.created_at).to be_within(1.minute).of(Time.current)
  end

  it "does not print anything — the customer and the kitchen already have their paper" do
    expect { described_class.call(user: cashier, payload: payload) }
      .not_to have_enqueued_job(Printing::DispatchProductionPrintsJob)
    expect { described_class.call(user: cashier, payload: payload(client_uuid: SecureRandom.uuid)) }
      .not_to have_enqueued_job(Printing::PrintReceiptJob)
  end

  it "is safe to repeat: the same client_uuid returns the order already made" do
    first = described_class.call(user: cashier, payload: payload)

    expect { @second = described_class.call(user: cashier, payload: payload) }.not_to change(Order, :count)

    expect(@second).to be_success
    expect(@second).to be_duplicate
    expect(@second.order).to eq(first.order)
    expect(Payment.where(order: first.order).count).to eq(1)
  end

  it "attributes the order to the cashier who rang it, not whoever is signed in at sync time" do
    order = described_class.call(user: other_cashier, payload: payload).order

    expect(order.user).to eq(cashier)
    expect(order.payments.sole.processed_by_user).to eq(cashier)
  end

  it "records a promo markdown as a discount on its line" do
    promo = create(:menu_promo, menu_item: burger, location: branch, promo_price_cents: 800, starts_at: 1.day.ago, ends_at: 1.day.from_now)
    line = payload[:items].first.merge(promo_id: promo.id, promo_label: promo.name, promo_discount_cents: 200)

    order = described_class.call(user: cashier, payload: payload(items: [line])).order

    expect(order.order_discounts.sole.amount_cents).to eq(400)
    expect(order.discount_cents).to eq(400)
  end

  it "keeps a modifier that has since been deleted as text on the line" do
    line = payload[:items].first.merge(modifiers: [{ id: SecureRandom.uuid, name: "Gone", price_adjustment_cents: 100 }])

    order = described_class.call(user: cashier, payload: payload(items: [line])).order

    expect(order.order_items.first.order_item_modifiers).to be_empty
    expect(order.order_items.first.notes).to include("no onions").and include("+ Gone")
  end

  it "puts the cash in the cashier's open drawer" do
    treasury = Treasury.create!(company: company, name: "Register", treasury_type: "cash_drawer",
                                balance_cents: 0, opening_balance_cents: 0)
    drawer = CashDrawerSession.create!(user: cashier, treasury: treasury, location: branch,
                                       session_date: BusinessDay.today(location: branch),
                                       opening_float_cents: 0, status: "open")

    order = described_class.call(user: other_cashier, payload: payload(drawer_session_id: drawer.id)).order

    expect(order.payments.sole.cash_drawer_session).to eq(drawer)
  end

  describe "payment method" do
    it "records an order queued without a method as cash" do
      order = described_class.call(user: cashier, payload: payload).order

      expect(order.payments.sole.payment_method).to eq("cash")
    end

    %w[instapay vodafone_cash].each do |method|
      it "records #{method} for exactly the total, whatever was tendered" do
        order = described_class.call(user: cashier, payload: payload(payment_method: method, tendered_cents: 9999)).order

        payment = order.payments.sole
        expect(payment.payment_method).to eq(method)
        expect(payment.amount_cents).to eq(order.total_cents)
        expect(order).to be_fully_paid
      end
    end

    it "records a staff meal against the staff member and the default treasury" do
      treasury = Treasury.create!(company: company, name: "Main", treasury_type: "safe", is_default: true,
                                  balance_cents: 100_000, opening_balance_cents: 100_000)
      staff = create(:user, company: company, role: "cashier", email: "staff@example.com")

      result = described_class.call(user: cashier, payload: payload(payment_method: "staff_deduction", staff_meal_user_id: staff.id))

      expect(result).to be_success
      order = result.order
      payment = order.payments.sole
      expect(payment.payment_method).to eq("staff_deduction")
      expect(payment.amount_cents).to eq(order.total_cents)
      expect(order.staff_meal_user).to eq(staff)
      expect(treasury.reload.balance_cents).to eq(100_000 - order.total_cents)
    end

    it "refuses a staff meal with no staff member, keeping the order queued" do
      Treasury.create!(company: company, name: "Main", treasury_type: "safe", is_default: true,
                       balance_cents: 0, opening_balance_cents: 0)

      result = described_class.call(user: cashier, payload: payload(payment_method: "staff_deduction"))

      expect(result).not_to be_success
      expect(Order.find_by(client_uuid: uuid)).to be_nil
    end

    it "refuses an unknown method" do
      result = described_class.call(user: cashier, payload: payload(payment_method: "card"))

      expect(result).not_to be_success
      expect(Order.find_by(client_uuid: uuid)).to be_nil
    end
  end

  it "records, but does not refuse, a price that differs from the menu" do
    line = payload[:items].first.merge(unit_price_cents: 100)

    result = described_class.call(user: cashier, payload: payload(items: [line]))

    expect(result).to be_success
    expect(result.order.order_items.first.unit_price_cents).to eq(100)
    entry = AuditLogEntry.find_by!(action: "order.offline_price_differs", record_id: result.order.id)
    expect(entry.changes_snapshot["lines"].first).to include("charged_cents" => 100, "menu_cents" => 1000)
  end

  it "leaves the audit trail alone when prices match the menu" do
    described_class.call(user: cashier, payload: payload)

    expect(AuditLogEntry.where(action: "order.offline_price_differs")).to be_none
  end

  describe "delivery" do
    def delivery(overrides = {})
      payload(order_type: "delivery", customer_name: "Mona", customer_phone: "01012345678",
              delivery_address: "12 Nile St, Apt 4").merge(overrides)
    end

    it "creates the customer and their address, and puts both on the order" do
      order = nil
      expect { order = described_class.call(user: cashier, payload: delivery).order }
        .to change(Customer, :count).by(1)

      expect(order.order_type).to eq("delivery")
      expect(order.delivery_address).to eq("12 Nile St, Apt 4")
      expect(order.customer).to have_attributes(name: "Mona", phone: "01012345678")
      expect(order.customer.addresses.sole.address).to eq("12 Nile St, Apt 4")
    end

    it "reuses a customer the system already has, matched by phone" do
      existing = Customer.create!(name: "Mona K", phone: "01012345678")
      existing.addresses.create!(address: "12 Nile St, Apt 4")

      expect { @order = described_class.call(user: cashier, payload: delivery).order }.not_to change(Customer, :count)

      expect(@order.customer).to eq(existing)
      expect(existing.addresses.count).to eq(1)
    end

    it "matches the customer's second phone too, and ignores spaces and dashes" do
      existing = Customer.create!(name: "Mona K", phone: "01099999999", phone_secondary: "01012345678")

      order = described_class.call(user: cashier, payload: delivery(customer_phone: "010 1234-5678")).order

      expect(order.customer).to eq(existing)
      expect(existing.addresses.pluck(:address)).to eq(["12 Nile St, Apt 4"])
    end

    it "adds a new address to a known customer without replacing their default" do
      existing = Customer.create!(name: "Mona K", phone: "01012345678")
      existing.addresses.create!(address: "Old address")

      described_class.call(user: cashier, payload: delivery)

      expect(existing.addresses.ordered.map(&:address)).to eq(["Old address", "12 Nile St, Apt 4"])
    end

    it "refuses delivery without an address or without a phone, leaving no customer behind" do
      no_address = described_class.call(user: cashier, payload: delivery(delivery_address: " "))
      no_phone = described_class.call(user: cashier, payload: delivery(customer_phone: ""))

      expect(no_address).not_to be_success
      expect(no_phone).not_to be_success
      expect(Customer.count).to eq(0)
      expect(Order.where(client_uuid: uuid)).to be_none
    end

    it "adds the delivery fee to the total, the payment and the drawer's driver payout" do
      treasury = Treasury.create!(company: company, name: "Register", treasury_type: "cash_drawer",
                                  balance_cents: 0, opening_balance_cents: 0)
      drawer = CashDrawerSession.create!(user: cashier, treasury: treasury, location: branch,
                                         session_date: BusinessDay.today(location: branch),
                                         opening_float_cents: 0, status: "open")

      order = described_class.call(user: cashier, payload: delivery(delivery_fee_cents: 3000, tendered_cents: 10_000,
                                                                     drawer_session_id: drawer.id)).order

      food = 2 * 1200 + 336 # two burgers with cheese, 14% VAT
      expect(order.delivery_fee_cents).to eq(3000)
      expect(order.total_cents).to eq(food + 3000)
      expect(order.delivery_fee_drawer_session_id).to eq(drawer.id)
    end

    it "takes a wallet payment for food plus fee" do
      order = described_class.call(user: cashier, payload: delivery(delivery_fee_cents: 3000, payment_method: "vodafone_cash")).order

      expect(order.payments.sole).to have_attributes(payment_method: "vodafone_cash", amount_cents: order.total_cents)
      expect(order.total_cents).to eq(2 * 1200 + 336 + 3000)
    end

    it "ignores a fee on a non-delivery order and a negative fee" do
      pickup = described_class.call(user: cashier, payload: payload(delivery_fee_cents: 3000)).order
      negative = described_class.call(user: cashier, payload: delivery(client_uuid: SecureRandom.uuid, delivery_fee_cents: -500)).order

      expect(pickup.delivery_fee_cents).to eq(0)
      expect(negative.delivery_fee_cents).to eq(0)
    end

    it "keeps a table or pickup order with no phone customer-less" do
      order = described_class.call(user: cashier, payload: payload(customer_phone: "", delivery_address: "x")).order

      expect(order.customer).to be_nil
      expect(order.delivery_address).to be_nil
    end

    it "attaches a dine-in order's customer by phone" do
      order = described_class.call(user: cashier, payload: payload(order_type: "table", table_number: "3",
                                                                   customer_phone: "01055554444")).order
      expect(order.customer).to have_attributes(phone: "01055554444")
    end

    context "when the cashier typed a phone on a pickup order" do
      it "attaches a pickup order's customer by phone, without saving an address" do
        existing = create(:customer, company: company, phone: "01012345678")
        order = described_class.call(user: cashier, payload: payload(customer_phone: "010 1234-5678", delivery_address: "x")).order

        expect(order.customer).to eq(existing)
        expect(order.delivery_address).to be_nil
        expect(existing.addresses).to be_empty
      end

      it "creates the customer from a new phone" do
        order = described_class.call(user: cashier, payload: payload(customer_phone: "01099887766", customer_name: "Hana")).order
        expect(order.customer).to have_attributes(phone: "01099887766", name: "Hana")
      end

      it "still syncs a pickup order with no phone, customer-less" do
        result = described_class.call(user: cashier, payload: payload(customer_phone: ""))
        expect(result).to be_success
        expect(result.order.customer).to be_nil
      end
    end
  end

  it "refuses an order with no items" do
    result = described_class.call(user: cashier, payload: payload(items: []))

    expect(result).not_to be_success
    expect(result.errors.first).to match(/no items/i)
    expect(Order.where(client_uuid: uuid)).to be_none
  end

  it "refuses a table order without a table number, and leaves nothing half-made" do
    result = described_class.call(user: cashier, payload: payload(order_type: "table", table_number: nil))

    expect(result).not_to be_success
    expect(Order.where(client_uuid: uuid)).to be_none
    expect(Payment.count).to eq(0)
  end

  it "refuses a menu item that no longer exists" do
    line = payload[:items].first.merge(menu_item_id: SecureRandom.uuid)

    result = described_class.call(user: cashier, payload: payload(items: [line]))

    expect(result).not_to be_success
    expect(Order.where(client_uuid: uuid)).to be_none
  end

  describe "an order carried over from the online register" do
    let(:draft) do
      Order.create!(user: cashier, location: branch, order_type: "pickup").tap do |order|
        order.order_items.create!(menu_item: burger, quantity: 2, unit_price_cents: 1000)
      end
    end

    it "discards the draft it replaces, with an audit entry, so the sale is not left behind unpaid" do
      result = described_class.call(user: cashier, payload: payload(replaces_order_id: draft.id))

      expect(result).to be_success
      expect(Order.exists?(draft.id)).to be(false)
      entry = AuditLogEntry.find_by(action: "order.discard", record_id: draft.id)
      expect(entry.changes_snapshot).to include("replaced_by_order_id" => result.order.id)
    end

    it "leaves a draft that was paid or sent to the kitchen in the meantime" do
      draft.payments.create!(payment_method: "cash", amount_cents: 100, tip_cents: 0, status: "completed", processed_by_user: cashier)
      sent = Order.create!(user: cashier, location: branch, order_type: "pickup", kitchen_sent_at: Time.current)

      described_class.call(user: cashier, payload: payload(replaces_order_id: draft.id))
      described_class.call(user: cashier, payload: payload(client_uuid: SecureRandom.uuid, replaces_order_id: sent.id))

      expect(Order.exists?(draft.id)).to be(true)
      expect(Order.exists?(sent.id)).to be(true)
    end

    it "still syncs when the draft is already gone" do
      result = described_class.call(user: cashier, payload: payload(replaces_order_id: SecureRandom.uuid))

      expect(result).to be_success
    end
  end

  describe "a table someone else took while the internet was down" do
    # Freeing a table on payment off: the paid offline order then holds the table too.
    let(:branch) { create(:location, company: company, table_service: true, table_count: 6, free_table_on_payment: false) }

    let!(:holder) do
      order = create(:order, user: other_cashier, company: company, location: branch,
                             order_type: "table", table_number: "3", status: "submitted")
      create(:order_item, order: order)
      order
    end

    it "leaves the table to the holder where paying frees a table: the synced order is already paid" do
      branch.update!(free_table_on_payment: true)
      result = described_class.call(user: cashier, payload: payload(order_type: "table", table_number: "3"))

      expect(result).to be_success
      expect(Order.table_orders(branch)["3"]).to contain_exactly(holder)
    end

    it "still syncs the paid order, and flags the clash for a manager" do
      result = described_class.call(user: cashier, payload: payload(order_type: "table", table_number: "3"))

      expect(result).to be_success
      expect(result.order.table_number).to eq("3")
      expect(result.order).to be_fully_paid
      expect(Order.table_orders(branch)["3"]).to contain_exactly(holder, result.order)

      entry = AuditLogEntry.find_by(action: "order.offline_table_clash")
      expect(entry.record).to eq(result.order)
      expect(entry.changes_snapshot).to include("table_number" => "3", "other_order_id" => holder.id)
    end

    it "flags nothing when the table was free" do
      described_class.call(user: cashier, payload: payload(order_type: "table", table_number: "4"))

      expect(AuditLogEntry.where(action: "order.offline_table_clash")).to be_empty
    end

    it "keeps the busy-table rule for ordinary orders" do
      order = Order.new(user: cashier, company: company, location: branch, order_type: "table", table_number: "3")

      expect(order).not_to be_valid
      expect(order.errors[:table_number]).to be_present
    end
  end

  describe "at a branch that makes the delivery area compulsory" do
    before do
      branch.update!(require_delivery_area: true)
      DeliveryArea.create!(company: company, location: branch, name: "Zamalek", fee_cents: 3_000)
    end

    it "still takes an offline delivery with no area, and flags it for a manager" do
      result = described_class.call(user: cashier,
                                    payload: payload(order_type: "delivery", customer_name: "Mona", customer_phone: "01012345678",
                                                     delivery_address: "12 Nile St"))

      expect(result).to be_success
      expect(result.order.status).to eq("submitted")
      expect(result.order.delivery_area).to be_nil
      entry = AuditLogEntry.find_by(action: "order.offline_no_delivery_area")
      expect(entry.record).to eq(result.order)
    end

    it "flags nothing for a pickup order" do
      described_class.call(user: cashier, payload: payload)

      expect(AuditLogEntry.where(action: "order.offline_no_delivery_area")).to be_empty
    end
  end
end
