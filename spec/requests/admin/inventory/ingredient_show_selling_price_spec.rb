# frozen_string_literal: true

require "rails_helper"

# A distribution company sells its products, so a product's page shows its
# selling price next to the cost and stock value cards, with the margin over
# cost, and flags a product that has no price. Restaurants don't see it.
RSpec.describe "Selling price card on the ingredient page", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:business_type) { "distribution" }
  let(:company) { create(:company, business_type: business_type) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }

  before do
    Current.company = company
    sign_in owner
  end

  def card = Nokogiri::HTML(response.body).at_css("[data-role='selling-price-card']")

  it "shows the price and the margin over cost" do
    product = create(:ingredient, company: company, ingredient_category: category,
                                  selling_price_cents: 10_000, cost_per_unit_cents: 7_500)

    get admin_inventory_ingredient_path(product)

    expect(card.text).to include(I18n.t("inventory.ingredients.show.selling_price"))
    expect(card.text).to include(ApplicationController.helpers.format_money(10_000))
    expect(card.text.squish).to include(I18n.t("inventory.ingredients.show.selling_margin", margin: "25"))
  end

  it "flags a product without a price, linking to its edit page" do
    product = create(:ingredient, company: company, ingredient_category: category, selling_price_cents: 0)

    get admin_inventory_ingredient_path(product)

    link = card.at_css("a")
    expect(link.text.squish).to eq(I18n.t("inventory.ingredients.index.no_selling_price"))
    expect(link["href"]).to eq(edit_admin_inventory_ingredient_path(product))
  end

  context "when the company is a restaurant" do
    let(:business_type) { "restaurant" }

    it "has no selling price card" do
      product = create(:ingredient, company: company, ingredient_category: category, selling_price_cents: 10_000)

      get admin_inventory_ingredient_path(product)

      expect(response).to have_http_status(:ok)
      expect(card).to be_nil
    end
  end
end
