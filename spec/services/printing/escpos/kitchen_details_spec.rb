# frozen_string_literal: true

require "rails_helper"

# An offer's fancy name ("2 Bites") prints with what it holds underneath, on every
# production ticket — and never on the customer receipt.
RSpec.describe "Kitchen details on tickets" do
  let(:company) { create(:company) }
  let(:branch) { create(:location, company: company) }
  let(:category) { create(:category, company: company) }
  let(:offer) do
    create(:menu_item, company: company, category: category, name: "2 Bites",
                       kitchen_details: "1 beef sandwich + coleslaw + V cola")
  end
  let(:burger) { create(:menu_item, company: company, category: category, name: "Burger") }
  let(:printer) do
    Printer.create!(company: company, location: branch, name: "Grill", printer_type: "kitchen",
                    connection_type: "network", host: "192.168.1.52", port: 9100,
                    paper_width: "80mm", active: true)
  end
  let(:order) do
    order = create(:order, company: company, location: branch, status: "submitted",
                           subtotal_cents: 2000, tax_cents: 0, total_cents: 2000)
    create(:order_item, order: order, menu_item: offer, unit_price_cents: 1000)
    create(:order_item, order: order, menu_item: burger, unit_price_cents: 1000)
    order.reload
  end

  before { Current.company = company }

  def texts(doc) = doc.entries.filter_map { |entry| (entry[:content] || entry[:left])&.strip }

  it "prints the contents under the offer on a production ticket" do
    doc = Printing::Escpos::ProductionTicketBuilder.new(order, printer: printer, order_items: order.order_items.to_a,
                                                               title: "Grill").build_debug
    lines = texts(doc)
    offer_at = lines.index("2 Bites")

    # Straight under the name (wrapped as the paper needs), before the next item.
    expect(lines[offer_at + 1]).to start_with("= 1 beef sandwich")
    expect(lines[(offer_at + 1)...lines.index("Burger")].join(" ")).to eq("= 1 beef sandwich + coleslaw + V cola")
    expect(lines.count { |line| line.start_with?("= ") }).to eq(1) # nothing for the plain burger
  end

  it "prints the contents on the kitchen ticket too" do
    doc = Printing::Escpos::KitchenTicketBuilder.new(order, printer: printer).build_debug
    expect(texts(doc).join(" ")).to include("2 Bites = 1 beef sandwich + coleslaw + V cola Burger")
  end

  it "keeps the contents off the customer receipt" do
    doc = Printing::Escpos::ReceiptBuilder.new(order, printer: printer).build_debug
    expect(texts(doc).join("\n")).not_to include("coleslaw")
  end

  it "wraps long contents to the paper width" do
    offer.update!(kitchen_details: Array.new(10) { |i| "item#{i}" }.join(" + "))
    lines = Printing::Escpos::TicketItemsTable.kitchen_details_lines(order.order_items.first.reload, limit: 20)

    expect(lines.size).to be > 1
    expect(lines.first).to start_with("= ")
    expect(lines).to all(satisfy { |line| line.length <= 20 })
  end
end
