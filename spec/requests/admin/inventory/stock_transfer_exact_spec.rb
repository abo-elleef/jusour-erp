# frozen_string_literal: true

require "rails_helper"

# Company#exact_stock_transfers: a transfer moves exactly what was requested.
# Only the requester may edit it, and only until it is sent.
RSpec.describe "Stock transfers: exact mode", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:exact) { true }
  let(:company) { create(:company, exact_stock_transfers: exact) }
  let(:requester) { create(:user, :owner, company: company) }
  let(:kitchen_user) { create(:user, :owner, company: company) }
  let(:kitchen) { create(:location, :central_kitchen, company: company) }
  let(:branch) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:items) { create_list(:ingredient, 2, company: company, ingredient_category: category, quantity_on_hand: 10) }
  let(:transfer) { create(:stock_transfer, from_location: kitchen, to_location: branch, requested_by: requester) }
  let(:lines) do
    items.map { |item| create(:stock_transfer_line, stock_transfer: transfer, ingredient: item, quantity_requested: 5) }
  end

  before do
    Current.company = company
    sign_in kitchen_user
    items.each do |item|
      create(:ingredient_location, location: kitchen, ingredient: item, quantity_on_hand: 10)
      StockBatch.create!(ingredient: item, location: kitchen, quantity_received: 10,
        quantity_remaining: 10, cost_per_unit_cents: 500, received_on: Date.current)
    end
    lines
  end

  def on_hand(location, item = items.first)
    location.ingredient_locations.find_by(ingredient: item)&.quantity_on_hand.to_d
  end

  def send_lines(*quantities, **extra)
    post send_transfer_admin_inventory_stock_transfer_path(transfer),
      params: { lines: lines.map(&:id).zip(quantities).to_h.compact, **extra }
  end

  def receive_lines(*quantities)
    post confirm_receipt_admin_inventory_stock_transfer_path(transfer),
      params: { shipment_id: transfer.stock_transfer_shipments.last.id,
                lines: lines.map(&:id).zip(quantities).to_h.compact }
  end

  def edit_quantity(quantity)
    patch admin_inventory_stock_transfer_path(transfer), params: {
      stock_transfer: { stock_transfer_lines_attributes: { "0" => { id: lines.first.id, ingredient_id: items.first.id, quantity_requested_input: quantity } } }
    }
  end

  def page
    get admin_inventory_stock_transfer_path(transfer)
    Nokogiri::HTML5(response.body)
  end

  describe "editing" do
    it "is refused for anyone but the requester" do
      get edit_admin_inventory_stock_transfer_path(transfer)
      expect(response).to redirect_to(admin_inventory_stock_transfer_path(transfer))
      expect(flash[:alert]).to eq(I18n.t("inventory.stock_transfers.errors.requester_only"))

      edit_quantity(2)
      expect(lines.first.reload.quantity_requested).to eq(5)
      expect(page.css("a[href='#{edit_admin_inventory_stock_transfer_path(transfer)}']")).to be_empty
    end

    it "is open to the requester until the request is sent" do
      sign_in requester
      edit_quantity(2)
      expect(lines.first.reload.quantity_requested).to eq(2)

      send_lines(2, 5)
      edit_quantity(1)
      expect(lines.first.reload.quantity_requested).to eq(2)
      expect(flash[:alert]).to eq(I18n.t("inventory.stock_transfers.errors.not_editable"))
    end

    it "leaves a draft open to everyone" do
      transfer.update!(status: "draft")
      get edit_admin_inventory_stock_transfer_path(transfer)
      expect(response).to have_http_status(:ok)
    end
  end

  describe "sending" do
    it "shows the quantities as text and sends exactly what the page posts" do
      doc = page
      expect(doc.css("input[type=number][name^=lines]")).to be_empty
      posted = doc.css("input[type=hidden][name^=lines]").to_h { |i| [i["name"][/\[(.+)\]/, 1], i["value"]] }
      expect(posted.keys).to match_array(lines.map(&:id))

      post send_transfer_admin_inventory_stock_transfer_path(transfer), params: { lines: posted }

      expect(transfer.reload).to be_awaiting_receipt
      expect(lines.map { |l| l.reload.quantity_sent }).to eq([5, 5])
    end

    it "refuses less, more, zero, or a missing line" do
      [[3, 5], [7, 5], [0, 5], [5, nil]].each do |quantities|
        send_lines(*quantities, allow_overage: "1")
        expect(flash[:alert]).to include(I18n.t("inventory.stock_transfers.errors.exact_send"))
      end
      expect(transfer.reload).to be_requested
      expect(transfer.stock_transfer_shipments).to be_empty
    end

    it "refuses a page opened before the requester changed the request" do
      lines.first.update!(quantity_requested: 8)
      send_lines(5, 5)
      expect(transfer.reload).to be_requested
    end

    it "sends nothing at all when one item is short at the source" do
      lines.first.update!(quantity_requested: 12)
      send_lines(12, 5)
      expect(flash[:alert]).to be_present
      expect(transfer.reload).to be_requested
      expect(transfer.stock_transfer_shipments).to be_empty
    end
  end

  describe "receiving" do
    before { send_lines(5, 5) }

    it "shows no quantity fields and completes the transfer in full" do
      expect(page.css("input[name^=lines]")).to be_empty

      receive_lines

      expect(transfer.reload).to be_completed
      expect(on_hand(kitchen)).to eq(5)
      expect(on_hand(branch)).to eq(5)
    end

    it "refuses a different quantity and moves no stock" do
      [[4, 5], [5, 6]].each { |quantities| receive_lines(*quantities) }

      expect(flash[:alert]).to include(I18n.t("inventory.stock_transfers.errors.exact_receive"))
      expect(transfer.reload).to be_awaiting_receipt
      expect(on_hand(kitchen)).to eq(10)
      expect(on_hand(branch)).to eq(0)
    end

    it "reopens the request when the shipment is voided" do
      post void_shipment_admin_inventory_stock_transfer_path(transfer),
        params: { shipment_id: transfer.stock_transfer_shipments.last.id }
      expect(transfer.reload).to be_requested
      expect(on_hand(kitchen)).to eq(10)
    end
  end

  # Parsed as HTML5, the way a browser does: a form nested in another is dropped.
  it "gives the void button its own form rather than the receipt's" do
    send_lines(5, 5)
    doc = page
    button = doc.css("button").find { |b| b.text.strip == I18n.t("inventory.stock_transfers.void_shipment") }
    form = doc.at_css("form##{button['form']}")
    expect(form["action"]).to eq(void_shipment_admin_inventory_stock_transfer_path(transfer,
      shipment_id: transfer.stock_transfer_shipments.last.id))
  end

  it "works together with one-step transfers" do
    company.update!(direct_stock_transfers: true)
    transfer.update!(status: "draft")
    post submit_admin_inventory_stock_transfer_path(transfer)
    expect(transfer.reload).to be_completed
    expect(on_hand(branch)).to eq(5)
  end

  context "when off" do
    let(:exact) { false }

    it "keeps the flexible flow: anyone edits, sends part, receives less" do
      edit_quantity(6)
      expect(lines.first.reload.quantity_requested).to eq(6)
      expect(page.css("input[type=number][name^=lines]").size).to eq(2)

      send_lines(4, 5)
      receive_lines(3, 5)

      expect(transfer.reload).to be_partially_received
      expect(on_hand(branch)).to eq(3)
    end
  end
end
