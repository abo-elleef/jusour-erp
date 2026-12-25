# frozen_string_literal: true

require "rails_helper"

# An admin looking into an order days later prints its receipt from their own
# browser (80mm page, print dialog), not at the branch's printer. It is the
# customer receipt as it is, with one more line: who printed it and when.
RSpec.describe "Admin order receipt print", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveSupport::Testing::TimeHelpers

  let(:company) { create(:company) }
  let!(:branch) { create(:location, company: company, name: "Main Branch") }
  let(:manager) { create(:user, :manager, company: company, name: "Mona Manager") }
  let(:cashier) { create(:user, company: company, role: "cashier", name: "Karim Cashier") }
  let(:menu_item) { create(:menu_item, company: company, name: "Falafel Wrap") }

  before do
    Current.company = company
    sign_in manager
  end

  def paid_order(**attrs)
    Current.company = company
    order = create(:order, user: cashier, company: company, location: branch, status: "completed",
                           order_type: "pickup", notes: "No onions please", **attrs)
    create(:order_item, order: order, menu_item: menu_item, quantity: 2, unit_price_cents: 4_500)
    order.recalculate_totals!
    create(:payment, order: order, payment_method: "cash", amount_cents: 10_000)
    order
  end

  it "links back to the orders list, with its filters, from the title line" do
    order = paid_order
    get admin_order_path(order, q: { status_eq: "completed" })

    h1 = Nokogiri::HTML(response.body).at("h1")
    back = h1.at_css("a")
    expect(back.text).to eq(I18n.t("admin.orders.title"))
    expect(back["href"]).to start_with(admin_orders_path)
    expect(CGI.unescape(back["href"])).to include("q[status_eq]=completed")
  end

  it "puts what the driver owes below the total when the area had an offer" do
    order = paid_order
    order.update_columns(order_type: "delivery", delivery_fee_cents: 1_800, delivery_fee_discount_cents: 1_700, total_cents: 10_800)
    get receipt_admin_order_path(order)

    text = Nokogiri::HTML(response.body).text
    labels = [I18n.t("printing.receipt.delivery_fee"), I18n.t("delivery_offer.discount"),
              I18n.t("printing.receipt.total"), I18n.t("printing.receipt.due_from_driver")]
    expect(text).to match(/#{labels.map { |label| Regexp.escape(label) }.join(".*")}\s*73\.00/m)
    expect(text).not_to include(I18n.t("printing.receipt.total_without_delivery"))
  end

  it "links to the receipt from the order page, in a new tab" do
    order = paid_order
    get admin_order_path(order)

    link = Nokogiri::HTML(response.body).at('[data-testid="order-print-receipt"]')
    expect(link["href"]).to eq(receipt_admin_order_path(order))
    expect(link["target"]).to eq("_blank")
  end

  it "renders the customer receipt on the receipt layout and opens the print dialog" do
    order = paid_order
    freeze_time

    expect { get receipt_admin_order_path(order) }.not_to change(PrintLog, :count)

    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    receipt = doc.at('[data-testid="order-receipt"]')
    expect(receipt["data-controller"]).to eq("auto-print")
    expect(doc.at("style").text).to include("80mm")

    text = receipt.text.squish
    expect(text).to include(order.display_number, I18n.t("printing.receipt.thank_you"))
    expect(text).to include("Falafel Wrap", "90.00", "No onions please")
    expect(text).to include(I18n.t("printing.receipt.change"), "10.00")
    expect(text).not_to include("Karim Cashier")
    printed = receipt.at('[data-testid="order-receipt-printed"]').text.squish
    expect(printed).to include("Mona Manager", I18n.l(Time.current, format: :short))
    expect(doc.css('[data-testid="order-receipt-item"]').size).to eq(1)
    expect(receipt.at('[data-testid="order-receipt-void"]')).to be_nil
  end

  it "marks a voided order as voided, with the reason and who voided it" do
    order = paid_order
    order.update!(status: "cancelled")
    OrderEvent.create!(order: order, user: manager, event_type: "void", description: "Wrong branch")

    get receipt_admin_order_path(order)

    banner = Nokogiri::HTML(response.body).at('[data-testid="order-receipt-void"]').text.squish
    expect(banner).to include(I18n.t("printing.receipt.voided"), "Wrong branch", "Mona Manager")
  end
end
