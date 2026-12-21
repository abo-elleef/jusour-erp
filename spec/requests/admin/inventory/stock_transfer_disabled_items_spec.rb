# frozen_string_literal: true

require "rails_helper"

# An item switched off at either end of a transfer blocks the request. The
# message has to name the item and the location, or nobody knows what to enable.
RSpec.describe "Transfers with items switched off at a location", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let(:store) { create(:location, :central_kitchen, company: company, name: "Main Store") }
  let(:branch) { create(:location, company: company, name: "Branch A") }
  let(:water) { create(:ingredient, company: company, name: "Water ") }
  let(:straws) { create(:ingredient, company: company, name: "Straws") }
  let(:gloves) { create(:ingredient, company: company, name: "Gloves") }

  before do
    Current.company = company
    sign_in owner
  end

  def only_at(ingredient, *locations)
    ingredient.update!(all_locations: false, restricted_location_ids: locations.map(&:id))
  end

  def message(item, locations, locale: :ar)
    I18n.t("activerecord.errors.models.stock_transfer_line.attributes.ingredient_id.not_available_at_location",
      item: item, locations: locations, locale: locale)
  end

  def alert_items
    Nokogiri::HTML(response.body).css("[role=alert] li").map { |li| li.text.strip }
  end

  def request_transfer(*ingredients, **extra)
    lines = ingredients.each_with_index.to_h do |ingredient, i|
      [i.to_s, { ingredient_id: ingredient.id, quantity_requested_input: "2", unit: ingredient.unit, position: i }]
    end
    post admin_inventory_stock_transfers_path, params: {
      stock_transfer: { from_location_id: store.id, to_location_id: branch.id, transferred_on: Date.current,
                        stock_transfer_lines_attributes: lines }, **extra
    }
  end

  it "names every blocked item and where it is off, and nothing else" do
    only_at(water, store)
    only_at(straws, branch)

    expect { request_transfer(water, gloves, straws) }.not_to change(StockTransfer, :count)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(alert_items).to eq([message("Water", "Branch A"), message("Straws", "Main Store")])
  end

  it "names both locations when the item is off at both" do
    only_at(water)

    request_transfer(water)

    expect(alert_items).to eq([message("Water", ["Main Store", "Branch A"].to_sentence(locale: :ar))])
  end

  { ar: "", en: "Item " }.each do |locale, label|
    it "reads as one clean sentence (#{locale})" do
      only_at(water, store)
      line = StockTransferLine.new(ingredient: water, unit: water.unit, quantity_requested: 1)
      transfer = StockTransfer.new(from_location: store, to_location: branch, requested_by: owner,
        company: company, stock_transfer_lines: [line])

      I18n.with_locale(locale) do
        transfer.valid?
        expect(transfer.errors.full_messages).to eq(["#{label}#{message("Water", "Branch A", locale: locale)}"])
        expect(line.errors.full_messages).to eq(["#{label}#{message("Water", "Branch A", locale: locale)}"])
      end
    end
  end

  it "names the item when it is switched off after the request was made" do
    request_transfer(water)
    transfer = StockTransfer.last
    create(:ingredient_location, location: store, ingredient: water, quantity_on_hand: 10)
    StockBatch.create!(ingredient: water, location: store, quantity_received: 10, quantity_remaining: 10,
      cost_per_unit_cents: 100, received_on: Date.current)
    only_at(water, store)

    post send_transfer_admin_inventory_stock_transfer_path(transfer)

    expect(flash[:alert]).to eq(message("Water", "Branch A"))
    expect(transfer.reload).to be_requested
  end

  describe "drafts" do
    let(:draft) do
      only_at(water, store)
      request_transfer(water, gloves, save_draft: "1")
      StockTransfer.last
    end

    it "keeps the item and its quantity, and names it on the draft page" do
      expect(draft).to be_draft
      expect(draft.stock_transfer_lines.map { |line| [line.ingredient, line.quantity_requested] })
        .to contain_exactly([water, 2], [gloves, 2])

      get admin_inventory_stock_transfer_path(draft)
      expect(alert_items).to eq([message("Water", "Branch A")])
    end

    it "is not submitted from its page while the item is off" do
      post submit_admin_inventory_stock_transfer_path(draft)

      expect(flash[:alert]).to eq(message("Water", "Branch A"))
      expect(draft.reload).to be_draft
    end

    it "is not submitted from the edit form while the item is off" do
      patch admin_inventory_stock_transfer_path(draft), params: { stock_transfer: { notes: "Tonight" } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(alert_items).to eq([message("Water", "Branch A")])
      expect(draft.reload).to be_draft
    end

    it "submits once the item is enabled" do
      draft
      water.update!(all_locations: true)

      post submit_admin_inventory_stock_transfer_path(draft)

      expect(draft.reload).to be_requested
      get admin_inventory_stock_transfer_path(draft)
      expect(alert_items).to be_empty
    end
  end
end
