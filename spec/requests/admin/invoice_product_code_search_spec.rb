# frozen_string_literal: true

require "rails_helper"

# On every invoice form the product picker carries each product's code, so
# typing a number like "23" (the old SkySoft item number) finds the product.
RSpec.describe "Product code in invoice product pickers", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let!(:bond) do
    create(:ingredient, company: company, ingredient_category: category, name: "Bond 6ml", code: "23")
  end

  before do
    Current.company = company
    sign_in owner
  end

  def picker_options
    holder = Nokogiri::HTML(response.body).css("[data-searchable-select-options]")
      .find { |node| node["data-searchable-select-options"].include?(bond.id) }
    expect(holder).to be_present
    JSON.parse(holder["data-searchable-select-options"])
  end

  {
    "customer invoice" => :new_admin_sales_customer_invoice_path,
    "credit note" => :new_admin_sales_credit_note_path,
    "vendor invoice" => :new_admin_inventory_vendor_invoice_path,
    "vendor credit note" => :new_admin_inventory_vendor_credit_note_path
  }.each do |form, path|
    it "gives the product's code on the #{form} form" do
      get public_send(path)
      expect(response).to have_http_status(:ok)

      option = picker_options.find { |o| o["value"] == bond.id }
      expect(option).to include("label" => "Bond 6ml", "code" => "23")
    end
  end
end

RSpec.describe ApplicationHelper, type: :helper do
  let(:company) { Current.company }
  let(:category) { IngredientCategory.create!(name: "Dental", position: 1, company: company) }
  let!(:bond) do
    Ingredient.create!(name: "Bond 6ml", code: "23", ingredient_category: category, unit: "pieces",
      reorder_threshold: 0, cost_per_unit_cents: 0, quantity_on_hand: 0, company: company)
  end

  it "adds the code only when asked" do
    expect(JSON.parse(helper.ingredient_search_options([bond])).first).not_to have_key("code")
    expect(JSON.parse(helper.ingredient_search_options([bond], codes: true)).first)
      .to include("label" => "Bond 6ml", "code" => "23")
  end
end
