# frozen_string_literal: true

require "rails_helper"

# A branch with "Allow adding items without PIN": a placed, unpaid order reopens
# without the edit-orders PIN. "Update order" asks for the PIN only when an item
# already placed was removed, lowered or made cheaper.
RSpec.describe "Add-only edits without the PIN", type: :request do
  include ActiveJob::TestHelper
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let!(:branch) do
    create(:location, company: company, name: "Main Branch").tap do |l|
      l.update!(edit_orders_pin: "864213", add_only_edits_without_pin: true)
    end
  end
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:menu_item) { create(:menu_item, company: company, base_price_cents: 5_000) }
  let(:pricier_item) { create(:menu_item, company: company, name: "Big", base_price_cents: 9_000) }

  before do
    Current.company = company
    sign_in cashier
    open_drawer_for(cashier, location: branch)
    allow_any_instance_of(MenuItem).to receive(:available_at_location?).and_return(true)
    get pos_path
  end

  def add(item = menu_item)
    post pos_order_items_path(menu_item_id: item.id), as: :turbo_stream
  end

  def cart_order
    Order.find(session[:current_order_id])
  end

  def place_and_reopen
    add
    order = cart_order
    patch pos_submit_path
    post unlock_edit_pos_order_path(order)
    order.reload
  end

  def line_of(order, item = menu_item)
    order.order_items.find_by!(menu_item_id: item.id)
  end

  it "reopens without a PIN and saves the placed basket" do
    order = place_and_reopen

    expect(response).to redirect_to(pos_path)
    expect(order).to be_editing_placed
    expect(order.edit_baseline).to eq("menu_item:#{menu_item.id}" => { "quantity" => 1, "value_cents" => 5_000 })
    expect(AuditLogEntry.where(action: "order.unlock_edit_add_only", record_id: order.id)).to exist
  end

  it "updates without a PIN when items were only added" do
    order = place_and_reopen
    add(pricier_item)
    patch pos_order_item_path(line_of(order)), params: { order_item: { quantity: 3 } }, as: :turbo_stream

    patch pos_submit_path

    order.reload
    expect(flash[:notice]).to eq(I18n.t("flash.pos.order_replaced", number: order.order_number))
    expect(order).not_to be_editing_placed
    expect(order.edit_count).to eq(1)
    expect(order.edit_baseline).to be_nil
  end

  it "asks for the PIN when a placed item was removed, and refuses a wrong one" do
    order = place_and_reopen
    add(pricier_item)
    delete pos_order_item_path(line_of(order)), as: :turbo_stream

    patch pos_submit_path
    expect(flash[:alert]).to eq(I18n.t("flash.pos.reduce_pin.required"))
    expect(order.reload).to be_editing_placed

    patch pos_submit_path, params: { pin: "000000" }
    expect(flash[:alert]).to eq(I18n.t("flash.pos.unlock.wrong_pin"))
    expect(order.reload).to be_editing_placed
    expect(order.edit_count).to eq(0)
  end

  it "takes the update with the right PIN and records what was taken off" do
    order = place_and_reopen
    delete pos_order_item_path(line_of(order)), as: :turbo_stream
    add(pricier_item)

    patch pos_submit_path, params: { pin: "864213" }

    order.reload
    expect(order).not_to be_editing_placed
    expect(order.edit_count).to eq(1)
    entry = AuditLogEntry.find_by!(action: "order.reduce_with_pin", record_id: order.id)
    expect(entry.changes_snapshot["baseline"]).to have_key("menu_item:#{menu_item.id}")
  end

  it "asks for the PIN when a placed quantity went down" do
    add
    order = cart_order
    patch pos_order_item_path(line_of(order)), params: { order_item: { quantity: 2 } }, as: :turbo_stream
    patch pos_submit_path
    post unlock_edit_pos_order_path(order)

    patch pos_order_item_path(line_of(order)), params: { order_item: { quantity: 1 } }, as: :turbo_stream
    expect(order.reload.edit_reduces_items?).to be(true)

    patch pos_submit_path
    expect(flash[:alert]).to eq(I18n.t("flash.pos.reduce_pin.required"))
  end

  it "shows the PIN dialog on Update order once something placed is taken off" do
    order = place_and_reopen
    get pos_path
    expect(response.body).not_to include('data-testid="update-order-needs-pin"')

    delete pos_order_item_path(line_of(order)), as: :turbo_stream
    expect(response.body).to include('data-testid="update-order-needs-pin"')
    expect(response.body).to include('data-testid="cart-reduce-pin-note"')
  end

  it "asks a manager for the PIN to take items off too" do
    manager = create(:user, company: company, role: "manager")
    order = place_and_reopen
    delete pos_order_item_path(line_of(order)), as: :turbo_stream
    add(pricier_item)

    sign_in manager
    open_drawer_for(manager, location: branch)
    get pos_path
    post unlock_edit_pos_order_path(order)
    patch pos_submit_path
    expect(flash[:alert]).to eq(I18n.t("flash.pos.reduce_pin.required"))
    expect(order.reload).to be_editing_placed

    patch pos_submit_path, params: { pin: "864213" }
    expect(order.reload).not_to be_editing_placed
  end

  context "when the branch has the setting off" do
    before { branch.update!(add_only_edits_without_pin: false) }

    it "still needs the PIN to reopen, and then nothing more at update" do
      add
      order = cart_order
      patch pos_submit_path

      post unlock_edit_pos_order_path(order)
      expect(flash[:alert]).to eq(I18n.t("flash.pos.unlock.wrong_pin"))

      post unlock_edit_pos_order_path(order), params: { pin: "864213" }
      expect(order.reload.edit_baseline).to be_nil
      add(pricier_item)
      delete pos_order_item_path(line_of(order)), as: :turbo_stream

      patch pos_submit_path
      expect(order.reload).not_to be_editing_placed
    end
  end
end
