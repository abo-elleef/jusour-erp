# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Ingredient adjustments: ingredient switcher", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let!(:cheese) { create(:ingredient, company: company, ingredient_category: category, name: "Cheese") }
  let!(:buns) { create(:ingredient, company: company, ingredient_category: category, name: "Buns") }
  let!(:retired) { create(:ingredient, company: company, ingredient_category: category, name: "Retired item", active: false) }

  before do
    Current.company = company
    sign_in owner
  end

  def movements_tab(ingredient, **params)
    get admin_inventory_ingredient_path(ingredient, tab: "movements", **params),
      headers: { "Turbo-Frame" => Admin::Inventory::IngredientsController::TAB_FRAME }
  end

  def switcher_options
    form = Nokogiri::HTML(response.body).at_css("form[data-controller='path-switch']")
    JSON.parse(form["data-searchable-select-options"]).map { |o| o["label"] }
  end

  it "lists active ingredients and opens the picked one's whole page on this tab" do
    movements_tab(cheese)

    expect(response).to have_http_status(:ok)
    expect(switcher_options).to eq(%w[Buns Cheese])
    form = Nokogiri::HTML(response.body).at_css("form[data-controller='path-switch']")
    expect(form["data-path-switch-template-value"]).to eq(admin_inventory_ingredient_path("__ID__"))
    expect(form["data-path-switch-frame-value"]).to eq("_top")
    expect(form.at_css("input[type=hidden][name=tab]")["value"]).to eq("movements")
  end

  it "still shows the current ingredient when it is inactive" do
    movements_tab(retired)

    expect(switcher_options).to eq(["Buns", "Cheese", "Retired item"])
  end

  it "carries the group-by-day view through the filter form" do
    movements_tab(cheese, group: "day")

    form = Nokogiri::HTML(response.body).at_css("form[data-controller='path-switch']")
    expect(form.at_css("input[type=hidden][name=group]")["value"]).to eq("day")
  end
end
