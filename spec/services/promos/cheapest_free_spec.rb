# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Cheapest free offer" do
  include ActiveSupport::Testing::TimeHelpers

  let(:company) { create(:company) }

  before { Current.company = company } # before let! below

  let(:branch) { create(:location, company: company, public_menu_enabled: true) }
  let(:cashier) { create(:user, :owner, company: company) }
  let(:beef) { create(:category, company: company, name: "Beef") }
  let(:chicken) { create(:category, company: company, name: "Chicken") }
  let(:drinks) { create(:category, company: company, name: "Drinks") }
  let(:big) { item("Big beef", beef, 14_000) }
  let(:mid) { item("Mid chicken", chicken, 12_000) }
  let(:small) { item("Small chicken", chicken, 11_000) }
  let(:cola) { item("Cola", drinks, 3_000) }
  let!(:offer) { create(:cheapest_free_offer, company: company, category_ids: [beef.id, chicken.id], name: "3 for 2") }
  let(:order) { create(:order, company: company, location: branch, user: cashier, status: "draft") }

  def item(name, category, price)
    create(:menu_item, company: company, category: category, name: name, base_price_cents: price, available: true)
      .tap { |i| create(:location_menu_item, location: branch, menu_item: i, available: true) }
  end

  def add(menu_item, quantity: 1, modifier_ids: [])
    line = Orders::ResolveLine.call(location: branch, menu_item_id: menu_item.id, quantity: quantity, modifier_ids: modifier_ids)
    Orders::AddLineService.call(order: order, line: line).tap { order.recalculate_totals! }
  end

  def free_rows = order.order_discounts.cheapest_free.reload.to_h { |d| [d.order_item.menu_item.name, d.amount_cents] }

  it "frees the cheapest of three across categories, and ignores other categories" do
    [big, mid, cola].each { |i| add(i) }
    expect(order.discount_cents).to eq(0)

    add(small)
    expect(free_rows).to eq("Small chicken" => 11_000)
    expect(order.total_cents).to eq(14_000 + 12_000 + 3_000)
  end

  it "frees the cheapest two of six, splitting a line when needed" do
    add(big, quantity: 5)
    add(small)
    expect(free_rows).to eq("Small chicken" => 11_000, "Big beef" => 14_000)
  end

  it "takes the offer's percentage off the cheapest piece, extras included" do
    offer.update!(set_size: 2, discount_percent: 50)
    group = ModifierGroup.create!(company: company, name: "Extras")
    cheese = group.modifiers.create!(name: "Cheese", price_adjustment_cents: 501)
    small.menu_item_modifier_groups.create!(modifier_group: group, position: 1)

    add(big)
    expect(free_rows).to eq({})

    add(small, modifier_ids: [cheese.id])
    expect(free_rows).to eq("Small chicken" => 5_751) # half of 115.01, rounded up
    expect(order.total_cents).to eq(14_000 + 11_501 - 5_751)
  end

  it "takes the percentage off one piece per full set" do
    offer.update!(set_size: 2, discount_percent: 30)
    add(big, quantity: 3)
    expect(free_rows).to eq("Big beef" => 4_200)

    add(small)
    expect(free_rows).to eq("Small chicken" => 3_300, "Big beef" => 4_200)
  end

  it "moves and drops the discount as lines change" do
    lines = [big, mid, small].map { |i| add(i) }
    lines.last.destroy!
    order.recalculate_totals!
    expect(free_rows).to eq({})
    expect(order.total_cents).to eq(26_000)

    add(big)
    expect(free_rows).to eq("Mid chicken" => 12_000)
  end

  it "compares prices with the chosen size" do
    group = ModifierGroup.create!(company: company, name: "Size")
    double = group.modifiers.create!(name: "Double", price_adjustment_cents: 3_500)
    small.menu_item_modifier_groups.create!(modifier_group: group, position: 1)

    add(big)
    add(mid)
    add(small, modifier_ids: [double.id])
    expect(free_rows).to eq("Mid chicken" => 12_000)
  end

  it "does not count a line already on a promo, and leaves the promo alone" do
    create(:menu_promo, company: company, menu_item: small, promo_price_cents: 9_000)
    [big, mid, small].each { |i| add(i) }
    expect(free_rows).to eq({})
    expect(order.discount_cents).to eq(2_000)

    add(mid)
    expect(free_rows).to eq("Mid chicken" => 12_000)
    expect(order.discount_cents).to eq(14_000)
  end

  it "does not count an item the offer leaves out" do
    side = item("Fries + cola", beef, 4_500)
    offer.update!(excluded_menu_item_ids: ["", side.id])
    add(big, quantity: 2)
    add(side)
    expect(free_rows).to eq({})

    add(mid)
    expect(free_rows).to eq("Mid chicken" => 12_000)
  end

  it "does not count combos" do
    combo = Combo.create!(company: company, name: "Box", price_cents: 5_000)
    order.order_items.create!(combo: combo, quantity: 3, unit_price_cents: 5_000)
    add(big, quantity: 2)
    expect(free_rows).to eq({})
  end

  it "applies only inside its dates and branch" do
    offer.update!(location: create(:location, company: company))
    add(big, quantity: 3)
    expect(free_rows).to eq({})

    offer.update!(location: branch, starts_at: 1.hour.from_now)
    order.recalculate_totals!
    expect(free_rows).to eq({})
  end

  it "keeps a placed order's total after the offer ends, even when reopened for editing" do
    add(big, quantity: 3)
    Orders::SubmitService.call(order)
    travel_to(3.days.from_now) do
      order.reload.recalculate_totals!
      expect(order.total_cents).to eq(28_000)

      order.update!(unlocked_for_edit_at: Time.current, unlocked_for_edit_by: cashier)
      add(cola)
      expect(order.total_cents).to eq(31_000)
    end
  end

  it "does not touch an order that has money on it" do
    add(big, quantity: 3)
    order.payments.create!(payment_method: "cash", amount_cents: 1_000, status: "completed", processed_by_user: cashier)
    offer.update!(active: false)
    order.recalculate_totals!
    expect(order.total_cents).to eq(28_000)
  end

  it "takes a cashier percentage from what is left after the free piece" do
    add(big, quantity: 3)
    order.order_discounts.create!(description: "Cashier", discount_type: "percentage", percent: 10, amount_cents: 1,
                                  applied_by: cashier, pin_approved: true)
    allow(Setting).to receive(:pos_discount_rounding_cents).and_return(0)
    order.recalculate_totals!
    expect(order.total_cents).to eq(25_200)
  end

  it "quotes a self-order the same as the order it becomes" do
    items = [big, mid, small].map { |i| { "menu_item_id" => i.id, "quantity" => 1 } }
    quote = Orders::QuoteService.call(location: branch, items: items)
    [big, mid, small].each { |i| add(i) }

    expect(quote.total_cents).to eq(order.total_cents).and eq(26_000)
    expect(quote.snapshot["lines"].map { |l| [l["offer_name"], l["discount_cents"]] })
      .to eq([[nil, 0], [nil, 0], ["3 for 2", 11_000]])
  end

  it "quotes a percentage offer the same as the order it becomes" do
    offer.update!(set_size: 2, discount_percent: 70)
    quote = Orders::QuoteService.call(location: branch, items: [big, small].map { |i| { "menu_item_id" => i.id, "quantity" => 1 } })
    [big, small].each { |i| add(i) }

    expect(quote.total_cents).to eq(order.total_cents).and eq(14_000 + 3_300)
  end

  it "shows the free piece as a discount on its item in the sales report" do
    [big, mid, small].each { |i| add(i) }
    order.update_columns(status: "completed", placed_at: Time.current, business_date: Date.current)
    report = Accounting::SalesReportService.new(Date.current, Date.current).call
    row = report[:by_item].find { |r| r[:name] == "Small chicken" }

    expect(row).to include(revenue_cents: 11_000, discount_cents: 11_000, net_cents: 0)
    expect(report[:summary]).to include(promo_cost_cents: 11_000, net_sales_cents: 26_000)
    expect(report[:by_item].sum { |r| r[:net_cents] }).to eq(26_000)
  end

  describe "offline register" do
    def sync(**line)
      payload = { client_uuid: SecureRandom.uuid, order_type: "pickup", location_id: branch.id, user_id: cashier.id,
                  payment_method: "cash", created_at: Time.current.iso8601,
                  items: [{ menu_item_id: big.id, quantity: 3, unit_price_cents: 14_000 }.merge(line)] }
      Orders::SyncOfflineOrderService.call(user: cashier, payload: payload)
    end

    it "keeps the discount the receipt was printed with, also after the offer ends" do
      offer.update!(active: false)
      result = sync(offer_id: offer.id, offer_label: offer.name, offer_discount_cents: 14_000)
      expect(result.errors).to eq([])
      expect(result.order.total_cents).to eq(28_000)
      expect(result.order.order_discounts.sole.cheapest_free_offer).to eq(offer)
    end

    it "does not add a discount the register did not give" do
      result = sync
      expect(result.errors).to eq([])
      expect(result.order.total_cents).to eq(42_000)
    end

    it "sends running offers, and ones starting within a day, in the snapshot" do
      soon = create(:cheapest_free_offer, company: company, category_ids: [drinks.id], starts_at: 5.hours.from_now, discount_percent: 50)
      create(:cheapest_free_offer, company: company, category_ids: [drinks.id], starts_at: 4.days.from_now, ends_at: 5.days.from_now)
      data = Orders::OfflineSnapshotService.call(user: cashier, location: branch, workstation: Workstation.create!(company: company, location: branch, name: "Till"), csrf_token: "x")
      expect(data[:cheapest_free_offers].pluck(:id, :discount_percent)).to contain_exactly([offer.id, 100], [soon.id, 50])
    end

    it "works out the same free pieces in the browser as on the server" do
      skip "node is not installed" unless system("which node > /dev/null 2>&1")

      random = Random.new(42)
      categories = %w[a b c]
      offers = [{ id: "x", name: "X", set_size: 3, category_ids: %w[a b], excluded_menu_item_ids: [2] }, { id: "y", name: "Y", set_size: 2, category_ids: %w[c], excluded_menu_item_ids: [], discount_percent: 35 }]
      carts = Array.new(300) do
        Array.new(random.rand(1..7)) do |i|
          { uid: i, menu_item_id: i, category: categories.sample(random: random), quantity: random.rand(1..4),
            unit_price_cents: (random.rand(0..6) * 1_000) + random.rand(0..3), promo_discount_cents: random.rand(5).zero? ? 100 : 0,
            modifiers: [{ price_adjustment_cents: random.rand(0..2) * 500 }] }
        end
      end
      server = carts.map do |cart|
        lines = cart.map do |l|
          Promos::CheapestFree::Line.new(key: l[:uid], menu_item_id: l[:menu_item_id], category_id: l[:category], quantity: l[:quantity], on_promo: l[:promo_discount_cents].positive?,
                                         unit_cents: l[:unit_price_cents] + l[:modifiers].sum { |m| m[:price_adjustment_cents] })
        end
        free = Promos::CheapestFree.call(lines, offers.map { |o| CheapestFreeOffer.new(o.slice(:name, :set_size, :discount_percent)).tap { |r| allow(r).to receive_messages(o.slice(:category_ids, :excluded_menu_item_ids)) } })
        cart.map { |l| free[l[:uid]]&.amount_cents.to_i }
      end

      js = %w[offline_totals cheapest_free].map { |f| Rails.root.join("app/javascript/utils/#{f}.js").read.sub(/^import .*\n/, "") }.join("\n")
      window = { starts_at: "2020-01-01T00:00:00Z", ends_at: "2100-01-01T00:00:00Z" }
      script = "#{js}\nconst carts = #{carts.to_json}, offers = #{offers.map { |o| o.merge(window) }.to_json};" \
               "console.log(JSON.stringify(carts.map((c) => applyCheapestFree(c, offers, (l) => l.category).map((l) => l.offer_discount_cents))))"
      out, status = Open3.capture2("node", "--input-type=module", stdin_data: script)

      expect(status).to be_success
      expect(JSON.parse(out)).to eq(server)
      expect(server.flatten.count(&:positive?)).to be > 100
    end
  end

  describe CheapestFreeOffer do
    it "refuses a category that is in another running offer at the same branch and time" do
      clash = build(:cheapest_free_offer, company: company, category_ids: [chicken.id, drinks.id], location: branch)
      expect(clash).not_to be_valid
      clash.category_ids = [drinks.id]
      expect(clash).to be_valid
      clash.assign_attributes(category_ids: [chicken.id], starts_at: 3.days.from_now, ends_at: 4.days.from_now)
      expect(clash).to be_valid
    end

    it "takes a whole percentage from 1 to 100, and is free unless told otherwise" do
      expect(described_class.new).to be_free
      [0, 101, 12.5, nil].each { |percent| expect(offer.tap { |o| o.discount_percent = percent }).not_to be_valid }
      [1, 30, 100].each { |percent| expect(offer.tap { |o| o.discount_percent = percent }).to be_valid }
    end

    it "cannot be deleted once used" do
      add(big, quantity: 3)
      expect(offer.destroy).to be(false)
    end
  end
end
