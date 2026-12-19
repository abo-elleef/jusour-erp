# frozen_string_literal: true

require "rails_helper"

# Printed bags bought at 125.00 a kilo. The kilo was first set at 15 bags (8.33
# each), then corrected to 80 (1.5625 each).
RSpec.describe "Cost after a unit rate correction", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let(:kitchen) { create(:location, :central_kitchen, company: company) }
  let(:kilo) { Unit.find_or_create_by!(name: "kg", company: company) }
  let(:bags) { create(:ingredient, name: "Bags", unit: "pieces", quantity_on_hand: 0, cost_per_unit_cents: 833.3333333333) }
  let!(:per_kilo) { bags.ingredient_units.create!(unit: kilo, base_units_per_unit: 15, purchase_unit: true, company: company) }
  let!(:invoice) do
    VendorInvoice.create!(company: company, supplier: Supplier.create!(name: "Printer", company: company), user: owner,
      location: kitchen, invoice_number: "INV-1", invoice_date: 10.days.ago.to_date, received_on: 10.days.ago.to_date,
      total_cents: 125_000).tap do |inv|
      VendorInvoiceLine.create!(vendor_invoice: inv, ingredient: bags, quantity: 10, unit: "kg",
        unit_price_cents: 12_500, line_total_cents: 125_000)
    end
  end
  let!(:at_old_cost) { batch(833.3333333333) }
  let!(:other_price) { batch(700) }

  before do
    CompanySetting.current_or_initialize.update!(ingredient_cost_from_average: true)
    bags.update_columns(average_cost_cents: 833.3333333333, average_cost_at: 5.days.ago)
    sign_in owner
  end

  def batch(cents)
    StockBatch.create!(ingredient: bags, location: kitchen, quantity_received: 100, quantity_remaining: 100,
      cost_per_unit_cents: cents, received_on: Date.current)
  end

  def offer = Inventory::RateChangeCost.offer(bags.reload)

  it "offers nothing until a rate changes" do
    expect(offer).to be_nil
    get admin_inventory_ingredient_path(bags)
    expect(response.body).not_to include("rate-change-cost")
  end

  it "shows the cost the last invoice gives, and changes it only when accepted" do
    per_kilo.update!(base_units_per_unit: 80)
    get admin_inventory_ingredient_path(bags)
    notice = Nokogiri::HTML(response.body).at_css("[data-testid=rate-change-cost]")
    expect(notice.text).to include("1.56")
    expect(bags.reload.cost_per_unit_cents).to be_within(0.01).of(833.33)

    post use_rate_change_cost_admin_inventory_ingredient_path(bags)
    expect(response).to redirect_to(admin_inventory_ingredient_path(bags))
    bags.reload
    expect([bags.cost_per_unit_cents, bags.average_cost_cents]).to eq([156.25, 156.25])
    expect(at_old_cost.reload.cost_per_unit_cents).to eq(156.25)
    expect(other_price.reload.cost_per_unit_cents).to eq(700)
    expect(bags.audits.last.audited_changes).to have_key("cost_per_unit_cents")
    expect(offer).to be_nil
  end

  it "does nothing on a second click" do
    per_kilo.update!(base_units_per_unit: 80)
    2.times { post use_rate_change_cost_admin_inventory_ingredient_path(bags) }
    expect(flash[:alert]).to eq(I18n.t("inventory.ingredients.rate_change_cost.nothing"))
    expect(bags.reload.cost_per_unit_cents).to eq(156.25)
  end

  it "ignores a rate change on a unit the last invoice was not bought in" do
    sack = bags.ingredient_units.create!(unit: Unit.create!(name: "sack", company: company), base_units_per_unit: 300, company: company)
    sack.update!(base_units_per_unit: 1600)
    expect(offer).to be_nil
  end

  it "still offers when another unit's rate was corrected after it, in the same save" do
    sack = bags.ingredient_units.create!(unit: Unit.create!(name: "sack", company: company), base_units_per_unit: 300, company: company)
    per_kilo.update!(base_units_per_unit: 80)
    sack.update!(base_units_per_unit: 1600)
    expect(offer).to have_attributes(unit: "kg", to_cents: 156.25)
  end

  # Mozzarella: the running average had already moved off the old-rate price
  # its batches still carry.
  it "reprices batches left at the old rate even when the cost has since moved" do
    per_kilo.update!(base_units_per_unit: 80)
    bags.update_columns(cost_per_unit_cents: 600, average_cost_cents: 600)
    Inventory::RateChangeCost.apply!(bags.reload)
    expect(at_old_cost.reload.cost_per_unit_cents).to eq(156.25)
    expect(other_price.reload.cost_per_unit_cents).to eq(700)
  end

  it "offers again when the switch to the running average undid a correction" do
    per_kilo.update!(base_units_per_unit: 80)
    bags.update!(cost_per_unit_cents: 156.25)
    bags.audits.last.update_columns(created_at: 1.hour.ago)
    bags.audits.where(action: "unit_rate_changed").update_all(created_at: 2.hours.ago)
    bags.update!(cost_per_unit_cents: 800)
    CompanySetting.current_or_initialize.update!(ingredient_cost_from_average_at: Time.current)
    expect(offer).to be_present
  end

  it "stops offering once someone has decided the cost" do
    per_kilo.update!(base_units_per_unit: 80)
    bags.update!(cost_per_unit_cents: 400)
    expect(offer).to be_nil
  end

  it "ignores an old rate change" do
    per_kilo.update!(base_units_per_unit: 80)
    bags.audits.where(action: "unit_rate_changed").update_all(created_at: 61.days.ago)
    expect(offer).to be_nil
  end

  it "refuses someone who may not edit costs" do
    per_kilo.update!(base_units_per_unit: 80)
    role = Role.create!(company: company, name: "No cost edits",
      permissions: Permission::KEYS.grep(/\Ainventory:/) - ["inventory:edit_costs"])
    sign_in create(:user, company: company, role: "custom", role_id: role.id, all_locations: true)
    get admin_inventory_ingredient_path(bags)
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("rate-change-cost")

    post use_rate_change_cost_admin_inventory_ingredient_path(bags)
    expect(bags.reload.cost_per_unit_cents).to be_within(0.01).of(833.33)
  end

  describe "the costs to correct list" do
    let(:page) { Nokogiri::HTML(response.body) }

    it "lists the ingredient, corrects it and comes back to the list" do
      per_kilo.update!(base_units_per_unit: 80)
      get admin_inventory_batch_price_checks_path
      row = page.css("[data-testid=cost-to-correct]").sole
      expect(row.text.squish).to include("Bags", "8.3333", "1.5625", "INV-1")

      post use_rate_change_cost_admin_inventory_ingredient_path(bags), params: { back: "price_check", location_id: kitchen.id }
      expect(response).to redirect_to(admin_inventory_batch_price_checks_path(location_id: kitchen.id, corrected_ingredient_id: bags.id))
      follow_redirect!
      expect(response.body).to include("cost-corrected")
      expect(response.body).not_to include("costs-to-correct")
      expect(bags.reload.cost_per_unit_cents).to eq(156.25)
    end

    it "is absent with nothing to correct, and leaves out inactive ingredients" do
      get admin_inventory_batch_price_checks_path
      expect(response.body).not_to include("costs-to-correct")

      per_kilo.update!(base_units_per_unit: 80)
      bags.update_columns(active: false)
      expect(Inventory::RateChangeCost.pending).to be_empty
    end

    it "counts in the setup issues link" do
      get setup_issues_admin_inventory_ingredients_path
      expect(response.body).not_to include("costs-to-correct-link")
      per_kilo.update!(base_units_per_unit: 80)
      get setup_issues_admin_inventory_ingredients_path
      expect(page.at_css("[data-testid=costs-to-correct-link]").text).to include(I18n.t("inventory.ingredients.index.costs_to_correct", count: 1))
    end

    it "hides the count without view_costs, and the button without edit_costs" do
      per_kilo.update!(base_units_per_unit: 80)
      keys = Permission::KEYS.grep(/\Ainventory:/)
      [%w[inventory:view_costs inventory:edit_costs], %w[inventory:edit_costs]].each do |missing|
        role = Role.create!(company: company, name: "Without #{missing.size}", permissions: keys - missing)
        sign_in create(:user, company: company, role: "custom", role_id: role.id, all_locations: true)
        if missing.include?("inventory:view_costs")
          get setup_issues_admin_inventory_ingredients_path
          expect(response).to have_http_status(:ok)
          expect(response.body).not_to include("costs-to-correct-link")
        else
          get admin_inventory_batch_price_checks_path
          expect(response.body).to include("cost-to-correct")
          expect(response.body).not_to include("use_rate_change_cost")
        end
      end
    end
  end
end
