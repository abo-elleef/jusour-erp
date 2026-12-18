# frozen_string_literal: true

require "rails_helper"

# The transfer page shows one thing at a time: tabs that appear only when they
# have something in them, opening on whatever is waiting to be done.
RSpec.describe "Stock transfer page tabs", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:kitchen) { create(:location, :central_kitchen, company: company, name: "Kitchen") }
  let(:branch) { create(:location, company: company, name: "Branch") }
  let(:ingredient) { create(:ingredient, company: company, name: "Flour") }
  let(:transfer) { create(:stock_transfer, company: company, from_location: kitchen, to_location: branch, requested_by: owner) }
  let!(:line) { create(:stock_transfer_line, stock_transfer: transfer, ingredient: ingredient, quantity_requested: 10) }

  before do
    Current.company = company
    Setting.set("restrict_stock_transfers_to_source", false)
    sign_in owner
  end

  def page(**params)
    get admin_inventory_stock_transfer_path(transfer, **params)
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML5(response.body)
  end

  def tabs(doc) = doc.css("[data-tabs-target=tab]").map { |tab| tab["data-tabs-name-param"] }
  def open_tabs(doc) = doc.css("[data-tabs-target=panel]").reject { |panel| panel.key?("hidden") }.map { |panel| panel["data-tab-panel"] }
  def items_header(doc) = doc.css("[data-tab-panel=items] thead th").map { |th| th.text.strip }
  def label(key) = I18n.t("inventory.stock_transfers.#{key}")

  def send_goods(quantity)
    post send_transfer_admin_inventory_stock_transfer_path(transfer), params: { lines: { line.id => quantity } }
  end

  def receive_goods(quantity)
    post confirm_receipt_admin_inventory_stock_transfer_path(transfer),
      params: { shipment_id: transfer.reload.open_shipments.first.id, lines: { line.id => quantity } }
  end

  it "opens a request on the send form" do
    doc = page

    expect(tabs(doc)).to eq(%w[now items])
    expect(open_tabs(doc)).to eq(["now"])
    expect(doc.css("[data-tab-panel=now] input[name='lines[#{line.id}]']").size).to eq(1)
    expect(items_header(doc)).not_to include(label("quantity_sent_total"), label("quantity_in_transit"))
  end

  it "opens on the receipt once everything is on its way, with no empty send form" do
    send_goods(10)
    doc = page

    expect(tabs(doc)).to eq(%w[now items shipments])
    expect(doc.css("[data-tab-panel=now] input[name=shipment_id]").size).to eq(1)
    expect(doc.css("input[name=send_token]")).to be_empty
    expect(items_header(doc)).to include(label("quantity_in_transit"))
  end

  it "offers sending the rest and closing short after a partial receipt" do
    send_goods(10)
    receive_goods(6)
    doc = page

    expect(open_tabs(doc)).to eq(["now"])
    expect(doc.at_css("[data-tab-panel=now]").text).to include(label("send_heading"), label("close_short_heading"))
    expect(doc.at_css("ol").text).to include(label("step_partly_received"))
  end

  it "opens a finished transfer on its items, without the all-zero columns" do
    IngredientLocation.find_or_initialize_by(ingredient: ingredient, location: kitchen).update!(quantity_on_hand: 50)
    send_goods(10)
    receive_goods(10)
    doc = page

    expect(tabs(doc)).to eq(%w[items shipments])
    expect(open_tabs(doc)).to eq(["items"])
    expect(items_header(doc)).to include(label("quantity_sent_total"), label("quantity_received_total"))
    expect(items_header(doc)).not_to include(label("quantity_in_transit"), label("quantity_pending_send"))
    expect(open_tabs(page(tab: "shipments"))).to eq(["shipments"])
    expect(open_tabs(page(tab: "now"))).to eq(["items"])
  end

  it "adds the shortage tab when the source went below zero" do
    send_goods(10)
    receive_goods(10)

    expect(tabs(page)).to eq(%w[items shipments shortage])
  end

  it "keeps the actions away from someone who only views stock" do
    allow_any_instance_of(InventoryPolicy).to receive(:transfer?).and_return(false)

    expect(tabs(page)).to eq(["items"])
  end

  it "keeps the print sheet outside the tabs, so it prints from any of them" do
    sheet = page.at_css("section.stock-transfer-print")

    expect(sheet).to be_present
    expect(sheet.ancestors("[data-controller=tabs]")).to be_empty
  end

  it "acts out the transfer's status with the truck" do
    truck = -> { page.at_css(".transfer-truck")["data-truck"] }

    expect(truck.call).to eq("loading")
    send_goods(10)
    expect(truck.call).to eq("driving")
    receive_goods(6)
    expect(truck.call).to eq("returning")
    send_goods(4)
    expect(truck.call).to eq("driving")
    receive_goods(4)
    expect(truck.call).to eq("arrived")
    transfer.update_columns(closed_short_at: Time.current, closed_short_by_id: owner.id)
    expect(truck.call).to eq("short")
  end

  it "keeps the truck home for a draft and a cancelled transfer" do
    { "draft" => "sleeping", "cancelled" => "cancelled" }.each do |status, state|
      transfer.update_columns(status: status)
      expect(page.at_css(".transfer-truck")["data-truck"]).to eq(state)
    end
  end

  it "prints from an icon that names itself" do
    button = page.at_css("button[onclick='window.print()']")

    expect(button.text.strip).to be_empty
    expect(button.to_h).to include("data-tip" => label("print"), "aria-label" => label("print"))
  end

  it "marks a short item on its own row in the shipment" do
    send_goods(10)
    receive_goods(6)

    row = page.at_css("[data-tab-panel=shipments] tbody tr:has(td.text-red-700)")
    expect(row.text).to include("Flour", I18n.t("inventory.stock_transfers.short_by", quantity: "4"))
  end

  it "cancels a request from an icon that names itself and asks first" do
    button = page.at_css("form[action='#{cancel_admin_inventory_stock_transfer_path(transfer)}'] button")

    expect(button.text.strip).to be_empty
    expect(button.to_h).to include("data-tip" => label("cancel"), "aria-label" => label("cancel"))
    expect(button.parent["data-turbo-confirm"]).to eq(label("cancel_confirm"))
  end

  # A box that scrolls on its own would keep the column titles from staying on screen.
  it "lets only the page scroll around its tables" do
    send_goods(4)
    tables = page.css("table.freeze-table").to_a # send, receive, items, shipments
    receive_goods(4)
    send_goods(6)
    receive_goods(6)
    tables += page.css("[data-tab-panel=shortage] table.freeze-table").to_a

    expect(tables.size).to eq(5)
    boxes = tables.flat_map { |table| table.ancestors.take_while { |box| box.name != "main" } }
    expect(boxes.map { |box| box["class"].to_s }.grep(/overflow-(?!clip)/)).to be_empty
  end

  it "loads a longer transfer with no more queries" do
    count_queries = lambda do
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { page }
      count
    end
    pack = Unit.find_or_create_by!(company: company, name: "test pack")
    add_line = lambda do |name|
      Current.company = company # a visit clears it
      item = create(:ingredient, company: company, name: name)
      item.ingredient_units.create!(unit_ref: pack, base_units_per_unit: 5)
      create(:stock_transfer_line, stock_transfer: transfer, ingredient: item, unit: pack, quantity_requested: 10)
    end

    add_line.call("Sugar")
    page # first visit fills caches
    short = count_queries.call
    5.times { |i| add_line.call("Item #{i}") }

    expect(count_queries.call).to eq(short)
  end

  it "shows each item's stock at the kitchen it leaves from" do
    other_kitchen = create(:location, :central_kitchen, company: company, name: "Bakery")
    bread = create(:ingredient, company: company, name: "Bread")
    dedicated = create(:stock_transfer_line, stock_transfer: transfer, ingredient: bread, quantity_requested: 5)
    dedicated.update_columns(source_location_id: other_kitchen.id)
    { [ingredient, kitchen] => 7, [ingredient, other_kitchen] => 70, [bread, other_kitchen] => 3, [bread, kitchen] => 30 }.each do |(item, place), quantity|
      IngredientLocation.find_or_initialize_by(ingredient: item, location: place).update!(quantity_on_hand: quantity)
    end

    lines = StockTransferLine.where(stock_transfer: transfer).to_a
    one_by_one = lines.to_h { |row| [row.ingredient.name, [row.available_at_source, row.available_batches_at_source]] }
    StockTransferLine.preload_source_stock(lines)

    expect(lines.to_h { |row| [row.ingredient.name, row.available_at_source] }).to eq("Flour" => 7, "Bread" => 3)
    expect(lines.to_h { |row| [row.ingredient.name, [row.available_at_source, row.available_batches_at_source]] }).to eq(one_by_one)
  end
end
