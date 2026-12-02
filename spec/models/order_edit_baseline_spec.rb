# frozen_string_literal: true

require "rails_helper"

# Order#edit_reduces_items? (add-only branches): compares the basket with the one
# saved when the placed order was reopened, item by item.
RSpec.describe Order, "#edit_reduces_items?" do
  let(:company) { create(:company) }
  let(:user) { create(:user, company: company) }
  let(:burger) { create(:menu_item, company: company) }
  let(:fries) { create(:menu_item, company: company, name: "Fries") }
  let(:order) { create(:order, user: user, company: company, status: "submitted") }
  let!(:line) { create(:order_item, order: order, menu_item: burger, quantity: 2, unit_price_cents: 5_000) }

  before do
    Current.company = company
    order.update!(unlocked_for_edit_at: Time.current, edit_baseline: order.edit_basket_snapshot)
  end

  it "is false with nothing changed or only additions" do
    expect(order.edit_reduces_items?).to be(false)
    create(:order_item, order: order, menu_item: fries, quantity: 1, unit_price_cents: 2_000)
    line.update!(quantity: 3)
    expect(order.reload.edit_reduces_items?).to be(false)
  end

  it "is false when a choice makes the line dearer" do
    line.update!(unit_price_cents: 6_000)
    expect(order.reload.edit_reduces_items?).to be(false)
  end

  it "is true when a choice makes the line cheaper at the same quantity" do
    line.update!(unit_price_cents: 4_000)
    expect(order.reload.edit_reduces_items?).to be(true)
  end

  it "is true when an item is swapped for a dearer one" do
    line.destroy!
    create(:order_item, order: order, menu_item: fries, quantity: 5, unit_price_cents: 9_000)
    expect(order.reload.edit_reduces_items?).to be(true)
  end

  it "still counts a placed item split over two lines" do
    line.update!(quantity: 1)
    create(:order_item, order: order, menu_item: burger, quantity: 1, unit_price_cents: 5_000)
    expect(order.reload.edit_reduces_items?).to be(false)
  end

  it "is false for an order reopened with the PIN (no baseline)" do
    order.update!(edit_baseline: nil)
    line.destroy!
    expect(order.reload.edit_reduces_items?).to be(false)
  end
end
