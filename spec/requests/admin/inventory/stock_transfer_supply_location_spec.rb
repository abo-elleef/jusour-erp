# frozen_string_literal: true

require "rails_helper"

# Some items may only be sent to branches from one central kitchen. The branch
# still asks the main store for everything; the dedicated items on that same
# request leave from their own kitchen.
RSpec.describe "Items dedicated to one central kitchen", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let(:store) { create(:location, :central_kitchen, company: company, name: "Main Store") }
  let(:lab) { create(:location, :central_kitchen, company: company, name: "The Lab") }
  let(:branch) { create(:location, company: company, name: "Branch A") }
  let(:category) { create(:ingredient_category, company: company) }
  let(:sauce) { item("Cheddar sauce", supply_location: lab) }
  let(:gloves) { item("Black gloves") }

  before do
    Current.company = company
    sign_in owner
    stock(sauce, store, 100, cost: 900)
    stock(sauce, lab, 50, cost: 250)
    stock(gloves, store, 100, cost: 70)
  end

  def item(name, **attrs)
    create(:ingredient, company: company, ingredient_category: category, name: name, cost_per_unit_cents: 100, **attrs)
  end

  def stock(ingredient, location, quantity, cost:)
    create(:ingredient_location, location: location, ingredient: ingredient, quantity_on_hand: quantity)
    StockBatch.create!(ingredient: ingredient, location: location, quantity_received: quantity,
      quantity_remaining: quantity, cost_per_unit_cents: cost, received_on: Date.current)
  end

  def from_lab_label
    I18n.t("inventory.stock_transfers.from_kitchen", location: "The Lab")
  end

  def on_hand(ingredient, location)
    IngredientLocation.find_by(location: location, ingredient: ingredient)&.quantity_on_hand.to_d
  end

  def request_transfer(from: store, to: branch, quantities: { sauce => 10, gloves => 5 }, **extra)
    post admin_inventory_stock_transfers_path, params: {
      stock_transfer: {
        from_location_id: from.id, to_location_id: to.id, transferred_on: Date.current,
        stock_transfer_lines_attributes: quantities.each_with_index.to_h do |(ingredient, qty), i|
          [i.to_s, { ingredient_id: ingredient.id, quantity_requested_input: qty.to_s, unit: ingredient.unit, position: i }]
        end
      }, **extra
    }
    StockTransfer.order(:created_at).last
  end

  def line_for(transfer, ingredient)
    transfer.stock_transfer_lines.reload.find_by(ingredient: ingredient)
  end

  def send_and_receive(transfer)
    post send_transfer_admin_inventory_stock_transfer_path(transfer), params: { send_token: SecureRandom.uuid }
    shipment = transfer.reload.open_shipments.first
    post confirm_receipt_admin_inventory_stock_transfer_path(transfer), params: { shipment_id: shipment.id }
    shipment.reload
  end

  describe "resolving the source" do
    it "points only the dedicated item at its own kitchen" do
      transfer = request_transfer

      expect(transfer.from_location).to eq(store)
      expect(line_for(transfer, sauce).source_location).to eq(lab)
      expect(line_for(transfer, gloves).source_location).to eq(store)
      expect(line_for(transfer, gloves).source_location_id).to be_nil
    end

    it "works the other way round, from a request addressed to the lab" do
      gloves.update!(supply_location: store)
      transfer = request_transfer(from: lab)

      expect(line_for(transfer, gloves).source_location).to eq(store)
      expect(line_for(transfer, sauce).source_location_id).to be_nil
    end

    it "leaves returns, transfers between kitchens and branch moves alone" do
      other_branch = create(:location, company: company, name: "Branch B")

      [[branch, store], [store, lab], [lab, store], [branch, other_branch]].each do |from, to|
        transfer = request_transfer(from: from, to: to, quantities: { sauce => 1 })
        expect(line_for(transfer, sauce).source_location).to eq(from), "#{from.name} → #{to.name}"
      end
    end

    it "falls back to the named source when the kitchen is closed" do
      lab.update!(active: false)
      expect(line_for(request_transfer, sauce).source_location).to eq(store)
    end

    it "keeps a submitted request as it was when the item changes later" do
      transfer = request_transfer
      sauce.update!(supply_location: nil)
      line = line_for(transfer, sauce)

      patch admin_inventory_stock_transfer_path(transfer), params: {
        stock_transfer: { notes: "x", stock_transfer_lines_attributes: { "0" => { id: line.id, ingredient_id: sauce.id, quantity_requested_input: "12", unit: sauce.unit } } }
      }

      expect(line.reload.quantity_requested).to eq(12)
      expect(line.source_location).to eq(lab)
    end

    it "resolves a draft with the rule in force when it is submitted" do
      sauce.update!(supply_location: nil)
      transfer = request_transfer(save_draft: "1")
      expect(transfer).to be_draft
      expect(line_for(transfer, sauce).source_location).to eq(store)

      sauce.update!(supply_location: lab)
      post submit_admin_inventory_stock_transfer_path(transfer)

      expect(transfer.reload).to be_requested
      expect(line_for(transfer, sauce).source_location).to eq(lab)
    end

    it "resolves again when the request is re-addressed" do
      transfer = request_transfer
      patch admin_inventory_stock_transfer_path(transfer), params: { stock_transfer: { from_location_id: lab.id } }
      transfer.reload

      expect(line_for(transfer, sauce).source_location_id).to be_nil
      expect(line_for(transfer, sauce).source_location).to eq(lab)
    end

    it "accepts an item the named store may not hold, if its own kitchen may" do
      sauce.update!(all_locations: false, restricted_location_ids: [lab.id, branch.id])
      transfer = request_transfer

      expect(transfer.stock_transfer_lines.count).to eq(2)
      expect(line_for(transfer, sauce).source_location).to eq(lab)
    end
  end

  describe "starting from a template" do
    let(:template) do
      StockTransferTemplate.create!(name: "Weekly", default_from_location: store, default_to_location: branch,
        stock_transfer_template_lines_attributes: [sauce, gloves].each_with_index.map do |ingredient, i|
          { ingredient_id: ingredient.id, default_quantity: 10, unit: ingredient.unit, position: i }
        end)
    end

    it "loads both items, and the form knows the dedicated one's kitchen" do
      get new_admin_inventory_stock_transfer_path(template_id: template.id)

      form = Nokogiri::HTML(response.body).at_css("[data-controller~='transfer-line-sources']")
      expect(form.css("input[name*='[ingredient_id]']").filter_map { |i| i["value"].presence }).to include(sauce.id, gloves.id)
      supply = JSON.parse(form["data-transfer-line-sources-supply-value"])
      expect(supply.keys).to eq([sauce.id])
      expect(supply.dig(sauce.id, "id")).to eq(lab.id)
    end

    it "resolves the source when the request is submitted" do
      post admin_inventory_stock_transfers_path, params: {
        stock_transfer: {
          stock_transfer_template_id: template.id,
          from_location_id: store.id, to_location_id: branch.id, transferred_on: Date.current,
          stock_transfer_lines_attributes: {
            "0" => { ingredient_id: sauce.id, quantity_requested_input: "10", unit: sauce.unit, position: 0 },
            "1" => { ingredient_id: gloves.id, quantity_requested_input: "5", unit: gloves.unit, position: 1 }
          }
        }
      }

      transfer = StockTransfer.order(:created_at).last
      expect(transfer.stock_transfer_template).to eq(template)
      expect(line_for(transfer, sauce).source_location).to eq(lab)
      expect(line_for(transfer, gloves).source_location).to eq(store)
    end
  end

  describe "moving the stock" do
    it "takes each item from its own kitchen at that kitchen's cost" do
      transfer = request_transfer
      send_and_receive(transfer)

      expect(transfer.reload).to be_completed
      expect(on_hand(sauce, lab)).to eq(40)
      expect(on_hand(sauce, store)).to eq(100)
      expect(on_hand(gloves, store)).to eq(95)
      expect(on_hand(sauce, branch)).to eq(10)
      expect(on_hand(gloves, branch)).to eq(5)
      expect(StockBatch.find_by(ingredient: sauce, location: branch).cost_per_unit_cents).to eq(250)

      rows = StockAdjustment.where(stock_transfer: transfer, ingredient: sauce)
      expect(rows.where(adjustment_type: "transfer_out").pluck(:location_id)).to eq([lab.id])
      expect(rows.pluck(:reason_notes).join).to include("The Lab")
    end

    it "sends the goods back to the kitchen they came from on a revert" do
      transfer = request_transfer
      shipment = send_and_receive(transfer)
      post revert_shipment_admin_inventory_stock_transfer_path(transfer),
        params: { shipment_id: shipment.id, revert_reason: "mistake" }

      expect(on_hand(sauce, lab)).to eq(50)
      expect(on_hand(sauce, store)).to eq(100)
      expect(on_hand(gloves, store)).to eq(100)
      expect(on_hand(sauce, branch)).to eq(0)
    end

    it "checks the stock of the item's own kitchen when sending is restricted" do
      allow(Setting).to receive(:restrict_stock_transfers_to_source?).and_return(true)
      transfer = request_transfer(quantities: { sauce => 60 })
      post send_transfer_admin_inventory_stock_transfer_path(transfer),
        params: { lines: { line_for(transfer, sauce).id => "60" } }

      expect(flash[:alert]).to be_present
      expect(transfer.reload).to be_requested
    end
  end

  describe "pages" do
    it "groups the send table by kitchen and shows each kitchen's stock" do
      transfer = request_transfer
      get admin_inventory_stock_transfer_path(transfer)
      html = Nokogiri::HTML(response.body)

      expect(html.css("[data-transfer-source]").map { |row| row["data-transfer-source"] }).to eq([store.id, lab.id])
      expect(response.body).to include(from_lab_label)
      expect(html.at_css("input[name='lines[#{line_for(transfer, sauce).id}]']").ancestors("tr").first.text).to include("50")
    end

    it "shows no kitchen headings on an ordinary transfer" do
      transfer = request_transfer(quantities: { gloves => 5 })
      get admin_inventory_stock_transfer_path(transfer)

      expect(Nokogiri::HTML(response.body).css("[data-transfer-source]")).to be_empty
      expect(response.body).not_to include("The Lab")
    end

    it "gives the form each item's kitchen" do
      get new_admin_inventory_stock_transfer_path
      form = Nokogiri::HTML(response.body).at_css("[data-controller~='transfer-line-sources']")

      expect(JSON.parse(form["data-transfer-line-sources-supply-value"])).to eq(
        sauce.id => { "id" => lab.id, "label" => from_lab_label }
      )
      expect(JSON.parse(form["data-transfer-line-sources-kitchens-value"])).to contain_exactly(store.id, lab.id)
    end

    it "lists both kitchens and finds the transfer from either" do
      transfer = request_transfer
      [store, lab].each do |kitchen|
        get admin_inventory_stock_transfers_path(location_id: kitchen.id)
        expect(response.body).to include(transfer.transfer_number)
      end
      expect(response.body).to include("Main Store + The Lab")
    end

    it "finds an item under the kitchen it left, not the one named" do
      transfer = request_transfer
      get admin_inventory_stock_transfers_path(from_location_id: lab.id, ingredient_id: sauce.id)
      expect(response.body).to include(transfer.transfer_number)
      get admin_inventory_stock_transfers_path(from_location_id: store.id, ingredient_id: sauce.id)
      expect(response.body).not_to include(transfer.transfer_number)
    end
  end

  it "reports the movement on the route it really took" do
    send_and_receive(request_transfer)
    range = { start_date: Date.current, end_date: Date.current }

    routes = Inventory::TransferTrendsService.new(**range).call.rows.map { |r| [r.ingredient, r.from_location] }
    expect(routes).to contain_exactly([sauce, lab], [gloves, store])

    from_lab = Inventory::TransferTrendsService.new(**range, from_location: lab).call
    expect(from_lab.rows.map(&:ingredient)).to eq([sauce])
    expect(from_lab.transfer_count).to eq(1)
  end

  describe "setting the kitchen" do
    it "saves it from the item form" do
      patch admin_inventory_ingredient_path(gloves), params: { ingredient: { supply_location_id: lab.id } }
      expect(gloves.reload.supply_location).to eq(lab)
      patch admin_inventory_ingredient_path(gloves), params: { ingredient: { supply_location_id: "" } }
      expect(gloves.reload.supply_location).to be_nil
    end

    it "only accepts a central kitchen inside the item's own locations" do
      expect(gloves.update(supply_location: branch)).to be(false)
      gloves.reload
      expect(gloves.update(all_locations: false, restricted_location_ids: [store.id], supply_location: lab)).to be(false)
    end

    it "saves many at once from the location access page, with history" do
      rows = { gloves.id => { all_locations: "1", supply_location_id: lab.id },
               sauce.id => { all_locations: "1", supply_location_id: lab.id } }
      patch bulk_update_admin_inventory_ingredient_availabilities_path, params: { availabilities: rows }

      expect(gloves.reload.supply_location).to eq(lab)
      expect(flash[:notice]).to eq(I18n.t("inventory.ingredient_availabilities.saved", count: 1))
      expect(gloves.audits.last.audited_changes).to eq("supply_location_id" => [nil, lab.id])

      get admin_inventory_ingredient_availabilities_path
      select = Nokogiri::HTML(response.body).at_css("#availability_#{gloves.id}_supply")
      expect(select.at_css("option[selected]")["value"]).to eq(lab.id)
    end

    it "leaves the kitchen alone when the row does not carry it" do
      patch bulk_update_admin_inventory_ingredient_availabilities_path,
        params: { availabilities: { sauce.id => { all_locations: "0", location_ids: [lab.id, branch.id] } } }
      expect(sauce.reload.supply_location).to eq(lab)
      expect(sauce.all_locations).to be(false)
    end

    it "refuses to scope an item away from its kitchen" do
      patch bulk_update_admin_inventory_ingredient_availabilities_path,
        params: { availabilities: { sauce.id => { all_locations: "0", location_ids: [store.id] } } }
      expect(flash[:alert]).to be_present
      expect(sauce.reload.all_locations).to be(true)
    end
  end
end
