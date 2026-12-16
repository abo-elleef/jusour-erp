# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Batch price check", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let(:supplier) { Supplier.create!(name: "Fresh Farms", company: company) }
  let(:location) { create(:location, :central_kitchen, company: company) }
  let!(:treasury) do
    Treasury.create!(name: "Main Safe", treasury_type: "safe",
      balance_cents: 500_000, opening_balance_cents: 500_000,
      is_default: true, company: company)
  end
  let(:category) { IngredientCategory.create!(name: "Produce", position: 1, company: company) }
  let!(:tomatoes) do
    Ingredient.create!(name: "Tomatoes", ingredient_category: category, unit: "kg",
      reorder_threshold: 1, cost_per_unit_cents: 250, quantity_on_hand: 0, company: company)
  end

  before { sign_in owner }

  # 4 kg for 10.00: 250 per kg.
  def post_invoice(quantity: 4, total: "10.00")
    post admin_inventory_vendor_invoices_path, params: {
      vendor_invoice: {
        supplier_id: supplier.id, location_id: location.id,
        invoice_date: Date.current, received_on: Date.current,
        vendor_invoice_lines_attributes: {
          "0" => { ingredient_id: tomatoes.id, quantity: quantity, line_total_dollars: total }
        }
      }
    }
    VendorInvoice.order(:created_at).last
  end

  def adjustment_batch(cost:, qty: 10)
    StockBatch.create!(ingredient: tomatoes, location: location, quantity_received: qty,
      quantity_remaining: qty, cost_per_unit_cents: cost, received_on: Date.current, batch_reference: "ADJ-1")
  end

  it "says all is clear when every batch has a believable price" do
    post_invoice

    get admin_inventory_batch_price_checks_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('data-testid="batch-price-all-clear"')
  end

  it "lists a zero-priced batch with the last invoice price and a fix" do
    invoice = post_invoice
    adjustment_batch(cost: 0)

    get admin_inventory_batch_price_checks_path

    expect(response.body).to include("Tomatoes")
    expect(response.body).to include(invoice.invoice_number)
    expect(response.body).to include('data-testid="kind-chip-zero_price"')
    expect(response.body).to include(I18n.t("inventory.batch_price_checks.fix_last_invoice", price: "2.5"))
  end

  def invoice_batch(invoice)
    StockBatch.find_by!(vendor_invoice_line_id: invoice.vendor_invoice_lines.first.id)
  end

  def fix_on_invoice = I18n.t("inventory.batch_price_checks.fix_on_invoice")

  # Unit changed, then corrected: the line was recalculated, the batch kept
  # the first conversion (اكياس لحمة, موتزريلا on production).
  it "gives a batch left on an old unit conversion its invoice line's price" do
    batch = invoice_batch(post_invoice) # 4 kg for 10.00: the line says 2.5 per kg
    batch.update_columns(quantity_received: 40, quantity_remaining: 40, cost_per_unit_cents: 25)

    get admin_inventory_batch_price_checks_path
    expect(response.body).to include(I18n.t("inventory.batch_price_checks.fix_invoice_line", price: "2.5"))

    post fix_admin_inventory_batch_price_checks_path, params: { ingredient_id: tomatoes.id, batch_ids: [batch.id] }
    expect(batch.reload.cost_per_unit_cents).to eq(250)
  end

  it "leaves a batch whose price is right alone, even if its received quantity is from an old conversion" do
    batch = invoice_batch(post_invoice)
    batch.update_columns(quantity_received: 40) # the line now says 4

    get admin_inventory_batch_price_checks_path
    expect(response.body).to include('data-testid="batch-price-all-clear"')
  end

  # The batch only repeats its invoice line, so the line is what is wrong
  # (نعناع on production: 36 boxes for 1,550 when a box costs 5).
  it "sends a far-off batch that matches its invoice line to the invoice" do
    wrong = invoice_batch(post_invoice(total: "100.00")) # 25 per kg
    post_invoice(total: "10.00")                          # last invoice: 2.5 per kg

    get admin_inventory_batch_price_checks_path
    expect(response.body).to include('data-testid="kind-chip-far_off"')
    expect(response.body).to include(fix_on_invoice)
    expect(::Inventory::BatchPriceCheck.new.rows.sole.fixable_problems).to be_empty

    # Fixing the batch alone leaves it apart from a line that is itself far
    # off, so the page still points at the invoice rather than back to 25.
    wrong.update_columns(cost_per_unit_cents: 250)
    problem = ::Inventory::BatchPriceCheck.new.rows.sole.problems.sole
    expect(problem.kinds).to eq(%w[line_mismatch])
    expect(problem).not_to be_fixable
  end

  it "names the unit on the price column and points the arrow along the reading direction" do
    post_invoice
    adjustment_batch(cost: 0)

    get admin_inventory_batch_price_checks_path(locale: "en")
    expect(response.body).to include("Price per kilogram")
    expect(response.body).to include("→ <span class=\"font-semibold text-green-700\">")

    get admin_inventory_batch_price_checks_path(locale: "ar")
    expect(response.body).to match(%r{السعر / [^<]+</th>})
    expect(response.body).to include("← <span class=\"font-semibold text-green-700\">")
  end

  it "sends stock from a void invoice to the invoice" do
    invoice = post_invoice
    invoice.update_columns(payment_status: "void")

    get admin_inventory_batch_price_checks_path(kind: "void_invoice")

    expect(response.body).to include('data-testid="kind-chip-void_invoice"')
    expect(response.body).to include(I18n.t("inventory.batch_price_checks.fix_on_invoice"))
    expect(response.body).not_to include(I18n.t("inventory.batch_price_checks.fix_last_invoice", price: "2.5"))
  end

  it "fixes a batch to the last invoice price and shows the result in the list" do
    post_invoice
    batch = adjustment_batch(cost: 0)

    post fix_admin_inventory_batch_price_checks_path, params: { ingredient_id: tomatoes.id, batch_ids: [batch.id] }

    expect(batch.reload.cost_per_unit_cents).to eq(250)
    expect(batch.audits.last.user).to eq(owner)
    expect(response).to redirect_to(admin_inventory_batch_price_checks_path(fixed: 1, fixed_ingredient_id: tomatoes.id))
    follow_redirect!
    expect(response.body).to include('data-testid="batch-price-fixed"')
    expect(response.body).to include('data-testid="batch-price-all-clear"')
  end

  context "for a user who can view inventory but not change its settings" do
    let(:viewer) { create(:user, :manager, company: company) }

    before do
      post_invoice
      role = Role.unscoped.find_by(company_id: company.id, key: "manager")
      role.update!(permissions: role.permission_keys - ["inventory:edit_costs"])
      sign_out owner
      sign_in viewer
    end

    it "shows the problems without fix buttons and refuses the fix" do
      batch = adjustment_batch(cost: 0)

      get admin_inventory_batch_price_checks_path
      expect(response.body).to include("Tomatoes")
      expect(response.body).not_to include(I18n.t("inventory.batch_price_checks.fix_last_invoice", price: "2.5"))

      post fix_admin_inventory_batch_price_checks_path, params: { ingredient_id: tomatoes.id, batch_ids: [batch.id] }
      expect(batch.reload.cost_per_unit_cents).to eq(0)
    end
  end
end
