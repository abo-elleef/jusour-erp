# frozen_string_literal: true

require "rails_helper"

# Step 5 of the running average plan: once the company has switched to the
# running average (step 6), the cost field is editable until the ingredient's
# first priced receipt, then it follows the average.
RSpec.describe "Locking the ingredient cost after the first priced receipt", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let(:supplier) { Supplier.create!(name: "Fresh Farms", company: company) }
  let(:location) { create(:location, :central_kitchen, company: company) }
  let!(:treasury) do
    Treasury.create!(name: "Main Safe", treasury_type: "safe", balance_cents: 500_000,
      opening_balance_cents: 500_000, is_default: true, company: company)
  end
  let(:category) { IngredientCategory.create!(name: "Produce", position: 1, company: company) }
  let!(:ingredient) do
    Ingredient.create!(name: "Tomatoes", ingredient_category: category, unit: "kg",
      reorder_threshold: 1, cost_per_unit_cents: 10_000, quantity_on_hand: 0, company: company)
  end

  before do
    sign_in owner
    CompanySetting.current_or_initialize.update!(ingredient_cost_from_average: true)
  end

  def receive_invoice(total:, quantity: 4)
    post admin_inventory_vendor_invoices_path, params: {
      vendor_invoice: {
        supplier_id: supplier.id, location_id: location.id,
        invoice_date: Date.current, received_on: Date.current,
        vendor_invoice_lines_attributes: {
          "0" => { ingredient_id: ingredient.id, quantity: quantity, line_total_dollars: total }
        }
      }
    }
  end

  def save_cost(dollars)
    patch admin_inventory_ingredient_path(ingredient), params: { ingredient: { cost_per_unit_dollars: dollars } }
    ingredient.reload.cost_per_unit_cents.to_d
  end

  context "before any priced receipt" do
    it "is not locked and takes a typed cost" do
      expect(ingredient.cost_locked?).to be(false)
      expect(save_cost("120")).to eq(12_000)
    end

    it "shows an editable field" do
      get edit_admin_inventory_ingredient_path(ingredient)

      expect(response.body).not_to include('data-testid="cost-locked"')
      expect(response.body).to match(/<input[^>]*type="number"[^>]*name="ingredient\[cost_per_unit_dollars\]"/)
    end

    it "stays editable when its only stock came in at zero" do
      ingredient.update_columns(average_cost_cents: 0)

      expect(ingredient.reload.cost_locked?).to be(false)
      expect(save_cost("120")).to eq(12_000)
    end
  end

  context "after a priced invoice" do
    before { receive_invoice(total: "10.00") } # 250c per kg

    it "locks the cost" do
      expect(ingredient.reload.cost_locked?).to be(true)
    end

    it "ignores a typed cost but saves the rest of the form" do
      patch admin_inventory_ingredient_path(ingredient),
        params: { ingredient: { cost_per_unit_dollars: "999", reorder_threshold: "7" } }

      ingredient.reload
      # The receipt already set the cost to the average (250c per kg).
      expect(ingredient.cost_per_unit_cents.to_d).to eq(250)
      expect(ingredient.reorder_threshold.to_d).to eq(7)
    end

    it "shows the cost read-only with the reason" do
      get edit_admin_inventory_ingredient_path(ingredient)

      expect(response.body).to include('data-testid="cost-locked"')
      expect(response.body).to match(/<input[^>]*disabled[^>]*data-testid="cost-locked"|<input[^>]*data-testid="cost-locked"[^>]*disabled/)
      expect(response.body).to include(I18n.t("inventory.ingredients.form.cost_locked_hint"))
    end

    it "says on the ingredient page where the cost comes from, with no last-invoice button" do
      get admin_inventory_ingredient_path(ingredient)

      expect(response.body).to include('data-testid="cost-locked-hint"')
      expect(response.body).not_to include("sync_cost_from_last_invoice")
    end
  end

  it "does not lock anything while the switch is off" do
    receive_invoice(total: "10.00")
    CompanySetting.find_by!(company_id: company.id).update!(ingredient_cost_from_average: false)

    expect(ingredient.reload.cost_locked?).to be(false)
    expect(save_cost("120")).to eq(12_000)
  end

  it "no longer routes the last-invoice fill" do
    expect(Rails.application.routes.url_helpers).not_to respond_to(:sync_cost_from_last_invoice_admin_inventory_ingredient_path)
  end
end
