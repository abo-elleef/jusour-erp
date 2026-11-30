# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Ingredient Purchases tab", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let(:frame) { { "Turbo-Frame" => Admin::Inventory::IngredientsController::TAB_FRAME } }
  let(:location) { create(:location, company: company, name: "Main kitchen") }
  let(:farms) { Supplier.create!(name: "Fresh Farms", company: company) }
  let(:market) { Supplier.create!(name: "City Market", company: company) }
  let(:tomatoes) { create(:ingredient, company: company, name: "Tomatoes", unit: "kg") }
  let(:onions) { create(:ingredient, company: company, name: "Onions", unit: "kg") }
  let(:money) { ->(cents) { ApplicationController.helpers.format_money(cents) } }

  def invoice(supplier, date, **attrs)
    VendorInvoice.create!(supplier: supplier, user: owner, location: location, company: company,
      invoice_date: date, received_on: date, **attrs)
  end

  let!(:older_line) do
    invoice(farms, Date.new(2026, 10, 1)).vendor_invoice_lines
      .create!(ingredient: tomatoes, quantity: 4, line_total_cents: 1_000)
  end
  let!(:newer_line) do
    invoice(market, Date.new(2026, 11, 1)).vendor_invoice_lines
      .create!(ingredient: tomatoes, quantity: 2, line_total_cents: 700)
  end
  let!(:void_line) do
    invoice(farms, Date.new(2026, 11, 10), payment_status: "void").vendor_invoice_lines
      .create!(ingredient: tomatoes, quantity: 9, line_total_cents: 9_900)
  end
  let!(:draft_line) do
    invoice(farms, Date.new(2026, 11, 20), draft: true).vendor_invoice_lines
      .create!(ingredient: tomatoes, quantity: 5, line_total_cents: 5_500)
  end
  let!(:other_ingredient_line) do
    invoice(farms, Date.new(2026, 11, 5)).vendor_invoice_lines
      .create!(ingredient: onions, quantity: 1, line_total_cents: 300)
  end

  let(:doc) { Nokogiri::HTML(response.body) }
  let(:invoice_links) { doc.css("tbody a[href*='vendor_invoices/']").pluck("href") }

  before { sign_in owner }

  context "with no filters" do
    before { get admin_inventory_ingredient_path(tomatoes, tab: "purchases"), headers: frame }

    it "lists posted lines of this ingredient newest first, linking each to its line on the invoice" do
      expect(invoice_links).to eq(
        [void_line, newer_line, older_line].map do |line|
          admin_inventory_vendor_invoice_path(line.vendor_invoice, at: ActionView::RecordIdentifier.dom_id(line))
        end
      )
    end

    it "counts posted lines, void included, next to the tab name" do
      tab = doc.css("nav a").find { |a| a.text.include?(I18n.t("inventory.ingredients.show.tabs.purchases")) }

      expect(tab.text).to include("3")
    end

    it "totals spend over the lines that were not voided" do
      expect(response.body).to include(money.call(1_700))
        .and include(money.call(283))
    end

    it "charts the price per unit on each invoice, one line per supplier, leaving void invoices out" do
      expect(response.body).to include('{"name":"City Market","data":[["2026-11-01",3.5]]}')
        .and include('{"name":"Fresh Farms","data":[["2026-10-01",2.5]]}')
    end
  end

  context "when filtered by supplier" do
    before { get admin_inventory_ingredient_path(tomatoes, tab: "purchases", supplier_id: market.id), headers: frame }

    it "keeps only that supplier's lines" do
      expect(invoice_links).to eq(
        [admin_inventory_vendor_invoice_path(newer_line.vendor_invoice, at: ActionView::RecordIdentifier.dom_id(newer_line))]
      )
    end

    it "charts only that supplier's prices" do
      expect(response.body).to include('"name":"City Market"')
      expect(response.body).not_to include('"name":"Fresh Farms"')
    end
  end

  context "when filtered by date range" do
    before do
      get admin_inventory_ingredient_path(tomatoes, tab: "purchases", start_date: "2026-10-15", end_date: "2026-11-05"),
        headers: frame
    end

    it "keeps only lines on invoices dated inside it" do
      expect(invoice_links.size).to eq(1)
      expect(invoice_links.first).to include(newer_line.vendor_invoice.id.to_s)
    end
  end

  context "with two receipts from one supplier on the same day" do
    let!(:same_day_line) do
      newer_line.vendor_invoice.vendor_invoice_lines.create!(ingredient: tomatoes, quantity: 3, line_total_cents: 1_800)
    end

    before { get admin_inventory_ingredient_path(tomatoes, tab: "purchases", supplier_id: market.id), headers: frame }

    it "plots their quantity-weighted average price" do
      expect(response.body).to include('"data":[["2026-11-01",5.0]]')
    end
  end

  context "with more than a page of lines" do
    let(:big_invoice) { invoice(farms, Date.new(2026, 9, 1)) }
    let(:next_link) { doc.css("a").find { |a| a.text.strip == I18n.t("actions.next") } }

    before do
      49.times { big_invoice.vendor_invoice_lines.create!(ingredient: tomatoes, quantity: 1, line_total_cents: 100) }
      get admin_inventory_ingredient_path(tomatoes, tab: "purchases", supplier_id: farms.id), headers: frame
    end

    it "pages inside the frame and keeps the filters" do
      expect(invoice_links.size).to eq(50)
      expect(next_link["href"]).to include("tab=purchases").and include("page=2").and include("supplier_id=#{farms.id}")
      expect(next_link["data-turbo-frame"]).to eq("ingredient_tab")
    end
  end

  context "when the invoice is opened from the tab" do
    let(:second_line) do
      newer_line.vendor_invoice.vendor_invoice_lines.create!(ingredient: onions, quantity: 1, line_total_cents: 100)
    end
    let(:picked_row) { doc.at_css("tr#vendor_invoice_line_#{newer_line.id}") }
    let(:other_row) { doc.at_css("tr#vendor_invoice_line_#{second_line.id}") }

    before do
      second_line
      get admin_inventory_vendor_invoice_path(newer_line.vendor_invoice, at: ActionView::RecordIdentifier.dom_id(newer_line))
    end

    it "scrolls to and tints only the linked line" do
      expect(picked_row["data-controller"]).to eq("scroll-here")
      expect(picked_row["class"]).to include("*:bg-amber-100")
      expect(other_row["data-controller"]).to be_nil
      expect(other_row["class"]).not_to include("bg-amber-100")
    end
  end
end
