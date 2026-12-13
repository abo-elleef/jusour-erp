# frozen_string_literal: true

require "rails_helper"

# Two per-company differences on stock transfers:
#   * distribution companies have no order-limit / counted-balance columns;
#   * Company#direct_stock_transfers finishes a transfer (send + receive) the
#     moment it is saved, instead of request → send → receive.
RSpec.describe "Stock transfers: direct mode and distribution columns", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:business_type) { "restaurant" }
  let(:direct) { false }
  let(:company) { create(:company, business_type: business_type, direct_stock_transfers: direct) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:kitchen) { create(:location, :central_kitchen, company: company, name: "Central Kitchen") }
  let(:branch) { create(:location, company: company, name: "Branch A") }
  let(:category) { create(:ingredient_category, company: company) }
  let(:ingredient) { create(:ingredient, company: company, ingredient_category: category, quantity_on_hand: 10.0) }

  before do
    Current.company = company
    sign_in owner
    create(:ingredient_location, location: kitchen, ingredient: ingredient, quantity_on_hand: 10.0)
    StockBatch.create!(ingredient: ingredient, location: kitchen, quantity_received: 10.0,
      quantity_remaining: 10.0, cost_per_unit_cents: 500, received_on: Date.current)
  end

  def post_transfer(quantity:, draft: false)
    params = {
      stock_transfer: {
        from_location_id: kitchen.id,
        to_location_id: branch.id,
        stock_transfer_lines_attributes: { "0" => { ingredient_id: ingredient.id, quantity_requested: quantity } }
      }
    }
    params[:save_draft] = "1" if draft
    post admin_inventory_stock_transfers_path, params: params
    StockTransfer.order(:created_at).last
  end

  def on_hand(location)
    location.ingredient_locations.find_by(ingredient: ingredient)&.quantity_on_hand.to_d
  end

  describe "columns" do
    let(:limit_label) { I18n.t("inventory.stock_transfers.order_limit") }
    let(:counted_label) { I18n.t("inventory.stock_transfers.counted_quantity") }

    context "restaurant" do
      it "shows order limit and counted balance on the form and the transfer page" do
        get new_admin_inventory_stock_transfer_path
        expect(response.body).to include(limit_label, counted_label)
        expect(response.body).to include("stock_transfer[stock_transfer_lines_attributes][0][counted_quantity]")

        transfer = post_transfer(quantity: 3)
        get admin_inventory_stock_transfer_path(transfer)
        expect(response.body).to include(limit_label, counted_label)
      end
    end

    context "distribution" do
      let(:business_type) { "distribution" }

      it "leaves both columns off the form and the transfer page" do
        get new_admin_inventory_stock_transfer_path
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(limit_label)
        expect(response.body).not_to include(counted_label)
        expect(response.body).not_to include("[counted_quantity]")
        expect(response.body).not_to include("[order_limit]")

        transfer = post_transfer(quantity: 3)
        get admin_inventory_stock_transfer_path(transfer)
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(limit_label)
        expect(response.body).not_to include(counted_label)
      end

      it "puts a template's quantity straight into the requested quantity" do
        template = StockTransferTemplate.create!(name: "Weekly", default_from_location: kitchen,
          default_to_location: branch,
          stock_transfer_template_lines_attributes: [{ ingredient_id: ingredient.id, default_quantity: 4 }])

        get new_admin_inventory_stock_transfer_path(template_id: template.id)

        expect(response).to have_http_status(:ok)
        field = Nokogiri::HTML(response.body)
          .at_css("input[name='stock_transfer[stock_transfer_lines_attributes][0][quantity_requested_input]']")
        expect(field["value"].to_d).to eq(4)
      end
    end
  end

  describe "one-step transfers" do
    context "when off" do
      it "leaves a new transfer as a request and moves no stock" do
        transfer = post_transfer(quantity: 3)

        expect(transfer).to be_requested
        expect(on_hand(kitchen)).to eq(10)
        expect(on_hand(branch)).to eq(0)
      end
    end

    context "when on" do
      let(:direct) { true }

      it "sends and receives the whole transfer as soon as it is saved" do
        transfer = post_transfer(quantity: 3)

        expect(response).to redirect_to(admin_inventory_stock_transfer_path(transfer))
        expect(flash[:notice]).to eq(I18n.t("flash.stock_transfer.completed_directly"))
        transfer.reload
        expect(transfer).to be_completed
        expect(transfer.sent_by).to eq(owner)
        expect(transfer.received_by).to eq(owner)
        line = transfer.stock_transfer_lines.first
        expect([line.quantity_sent, line.quantity_received]).to eq([3, 3])
        expect(transfer.stock_transfer_shipments.pluck(:status)).to eq(["received"])
        expect(on_hand(kitchen)).to eq(7)
        expect(on_hand(branch)).to eq(3)
        expect(transfer.stock_adjustments.pluck(:adjustment_type)).to contain_exactly("transfer_out", "transfer_in")
      end

      it "still saves a draft without moving stock" do
        transfer = post_transfer(quantity: 3, draft: true)

        expect(transfer).to be_draft
        expect(on_hand(kitchen)).to eq(10)
      end

      it "finishes a draft when it is submitted" do
        transfer = post_transfer(quantity: 3, draft: true)

        post submit_admin_inventory_stock_transfer_path(transfer)

        expect(transfer.reload).to be_completed
        expect(on_hand(branch)).to eq(3)
      end

      it "moves nothing and keeps the request when the source is short" do
        transfer = post_transfer(quantity: 25)

        expect(flash[:alert]).to start_with(I18n.t("flash.stock_transfer.direct_failed", error: "").strip)
        transfer.reload
        expect(transfer).to be_requested
        expect(transfer.stock_transfer_shipments).to be_empty
        expect(transfer.stock_transfer_lines.first.quantity_sent).to eq(0)
        expect(on_hand(kitchen)).to eq(10)
        expect(on_hand(branch)).to eq(0)
      end

      it "labels the save button for a direct transfer" do
        get new_admin_inventory_stock_transfer_path
        expect(response.body).to include(I18n.t("inventory.stock_transfers.submit_direct"))
        expect(response.body).not_to include(I18n.t("inventory.stock_transfers.submit_request"))
      end
    end
  end
end
