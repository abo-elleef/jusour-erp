# frozen_string_literal: true

require "rails_helper"

# Distribution sells its products, so the inventory list shows each product's
# selling price and flags in red the ones that have none, with a filter chip.
# Restaurants don't see any of it.
RSpec.describe "Selling price on the ingredients list", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:business_type) { "distribution" }
  let(:company) { create(:company, business_type: business_type) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }

  before { Current.company = company }

  let!(:priced) do
    create(:ingredient, company: company, ingredient_category: category, name: "Priced Soap", selling_price_cents: 2_500)
  end
  let!(:unpriced) do
    create(:ingredient, company: company, ingredient_category: category, name: "Unpriced Soap", selling_price_cents: 0)
  end

  before { sign_in owner }

  def row(name)
    Nokogiri::HTML(response.body).css("table tbody tr").find { |tr| tr.text.include?(name) }
  end

  def no_price = I18n.t("inventory.ingredients.index.no_selling_price")

  it "shows the price, and flags a product without one" do
    get admin_inventory_ingredients_path

    expect(row("Priced Soap").at_css("[data-role='selling-price']").text.squish)
      .to eq(ApplicationController.helpers.format_amount(2_500))
    flag = row("Unpriced Soap").at_css("[data-role='selling-price'] a")
    expect(flag.text.squish).to eq(no_price)
    expect(flag["href"]).to eq(edit_admin_inventory_ingredient_path(unpriced))
  end

  it "filters to the products without a selling price" do
    get admin_inventory_ingredients_path(stock: "no_price")

    expect(row("Unpriced Soap")).to be_present
    expect(row("Priced Soap")).to be_nil
  end

  it "sorts by selling price" do
    get admin_inventory_ingredients_path(sort: "selling_price_cents", dir: "asc")

    names = Nokogiri::HTML(response.body).css("table tbody tr td:nth-child(2) a").map { |a| a.text.squish }
    expect(names.index("Unpriced Soap")).to be < names.index("Priced Soap")
  end

  context "for a restaurant" do
    let(:business_type) { "restaurant" }

    it "shows no selling price column or flag" do
      get admin_inventory_ingredients_path(stock: "no_price")

      expect(response.body).not_to include(no_price)
      expect(row("Priced Soap")).to be_present
      expect(response.body).not_to include("data-role=\"selling-price\"")
    end
  end
end
