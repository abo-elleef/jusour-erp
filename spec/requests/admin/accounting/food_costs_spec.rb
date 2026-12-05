# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Accounting food cost", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let!(:branch) { create(:location, company: company, name: "Main Branch", food_cost_target_pct: 25) }
  let(:range) { { start_date: Date.current, end_date: Date.current } }

  before do
    Current.company = company
    sign_in owner
    beef = create(:ingredient, company: company, name: "Beef", cost_per_unit_cents: 400)
    tea_leaves = create(:ingredient, company: company, name: "Tea leaves", cost_per_unit_cents: 50)
    @burger = create(:menu_item, company: company, name: "Burger", base_price_cents: 1000) # 40%
    @tea = create(:menu_item, company: company, name: "Tea", base_price_cents: 500)        # 10%
    @water = create(:menu_item, company: company, name: "Water", base_price_cents: 300)    # no recipe
    Recipe.create!(menu_item: @burger, ingredient: beef, quantity_used: 1, unit: "kg")
    Recipe.create!(menu_item: @tea, ingredient: tea_leaves, quantity_used: 1, unit: "kg")
    order = create(:order, user: owner, company: company, location: branch, status: "completed",
                           subtotal_cents: 0, total_cents: 0, created_at: Time.zone.now.change(hour: 12))
    create(:order_item, order: order, menu_item: @burger, quantity: 8, unit_price_cents: 1000)
    create(:order_item, order: order, menu_item: @tea, quantity: 2, unit_price_cents: 500)
    create(:order_item, order: order, menu_item: @water, quantity: 1, unit_price_cents: 300)
  end

  def doc = Nokogiri::HTML(response.body)

  it "shows each item against the target, with what to do about those above it" do
    get admin_accounting_food_costs_path(range.merge(tab: "review"))

    expect(response).to have_http_status(:ok)
    review = doc.css("[data-testid=review-row]").map { |li| li.text.squish }
    expect(review.size).to eq(2)
    expect(review.first).to start_with("Burger")
    expect(doc.css("[data-testid=review-row]").first.css("[data-testid=rec-portion]")).to be_present
    expect(review.last).to start_with("Water")
    expect(response.body).to include(admin_menu_item_path(@burger))
    expect(response.body).to include(admin_menu_item_path(@water, tab: "recipe"))
    # 3,300 cost on 9,000 sales of items with a recipe, beside the title.
    expect(doc.at_css("[data-testid=food-cost-overall]").text.squish).to start_with("36.7%")
    # Needs review shows alone: the table is on its own tab.
    expect(doc.at_css("[data-testid=tab-review]")["aria-current"]).to eq("page")
    expect(doc.at_css("[data-testid=tab-review]").text.squish).to end_with("2")
    expect(doc.at_css("[data-testid=tab-items]").text.squish).to end_with("3")
    expect(doc.at_css("[data-testid=tab-costs]")).to be_nil # cost follows the running average: no drift tab
    expect(doc.at_css("[data-testid=food-cost-table]")).to be_nil
  end

  it "opens on All items, the first tab, keeping the filters in the tab links" do
    get admin_accounting_food_costs_path(range)

    expect(doc.css("[data-testid^=tab-]").map { |a| a["data-testid"] }).to eq(%w[tab-items tab-review])
    expect(doc.at_css("[data-testid=tab-items]")["aria-current"]).to eq("page")
    expect(doc.at_css("[data-testid=food-cost-review]")).to be_nil
    # 8 × 400 = 3,200 cost on 8,000 sales against 25% → 12.00 above target.
    expect(doc.at_css("[data-testid=food-cost-totals]").text).to include("12.00")
    expect(doc.at_css("[data-testid=tab-review]")["href"]).to include("start_date=#{Date.current}", "tab=review")
    expect(doc.at_css("[data-testid=tab-items]")["href"]).not_to include("tab=")
    # The filter form is outside the tab frame: the tab joins it from inside,
    # so Apply keeps you on this tab even after moving between tabs.
    form = doc.at_css("form#food-cost-filters")
    expect(form.css("input[type=hidden][name=tab]")).to be_empty
    get admin_accounting_food_costs_path(range.merge(tab: "review"))
    expect(doc.css("turbo-frame#food_cost_tab input[type=hidden][name=tab][form=food-cost-filters]").map { |i| i["value"] }).to eq(%w[review])
  end

  it "says so when nothing needs review, and hides the section when nothing sold" do
    Recipe.create!(menu_item: @water, ingredient: Ingredient.find_by!(name: "Tea leaves"), quantity_used: 1, unit: "kg")
    branch.update!(food_cost_target_pct: 50)
    get admin_accounting_food_costs_path(range.merge(tab: "review"))

    expect(doc.css("[data-testid=review-row]")).to be_empty
    all_clear = doc.at_css("[data-testid=food-cost-review-all-clear]")
    expect(all_clear.text).to include(I18n.t("accounting.food_costs.review.all_clear", locale: :ar))
    expect(response.body).not_to include("المبيعات بعد العروض)، وما يجب فعله")

    get admin_accounting_food_costs_path(start_date: Date.current - 400, end_date: Date.current - 399)
    expect(doc.at_css("[data-testid=food-cost-review]")).to be_nil
    expect(doc.at_css("[data-testid=food-cost-tabs]")).to be_nil
    expect(doc.at_css("[data-testid=food-cost-overall]")).to be_nil
  end

  it "sends an old Ingredient costs link to All items" do
    get admin_accounting_food_costs_path(range.merge(tab: "costs"))

    expect(doc.at_css("[data-testid=tab-costs]")).to be_nil
    expect(doc.at_css("[data-testid=tab-items]")["aria-current"]).to eq("page")
    expect(doc.at_css("[data-testid=food-cost-table]")).to be_present
  end

  it "narrows the table to one status" do
    get admin_accounting_food_costs_path(range.merge(tab: "items", status: "within"))

    names = doc.css("[data-testid=food-cost-table] tbody tr").map { |tr| tr.css("td").first.text.squish }
    expect(names).to eq(%w[Tea])
    # The total row adds up the rows shown, not the whole filter.
    expect(doc.at_css("[data-testid=food-cost-totals]").text.squish).to include("10.00")
  end

  it "splits the table by category, each with its own subtotal row" do
    mains = create(:category, company: company, name: "Mains", position: 1)
    drinks = create(:category, company: company, name: "Drinks", position: 2)
    @burger.update!(category: mains)
    @tea.update!(category: drinks)
    @water.update!(category: create(:category, company: company, name: "Sides", position: 3))
    get admin_accounting_food_costs_path(range)

    expect(doc.at_css("[data-testid=view-flat]")["aria-current"]).to eq("true")
    expect(doc.css("[data-testid=category-group]")).to be_empty

    get admin_accounting_food_costs_path(range.merge(view: "grouped"))
    groups = doc.css("[data-testid=category-group]")
    headers = groups.map { |g| g.at_css("[data-testid=category-group-header] td").text.squish }
    # Menu order, not the sort of the rows inside.
    expect(headers).to eq(["Mains (1)", "Drinks (1)", "Sides (1)"])
    # Mains: 8 burgers, 3,200 cost on 8,000 sales = 40% against 25% → 12.00 above.
    mains_header = groups.first.at_css("[data-testid=category-group-header]").text.squish
    expect(mains_header).to include("40.0%", "+15.0", "12.00")
    expect(groups.first.css("tr").last.css("td").first.text.squish).to eq("Burger")
    # A category with no recipe at all has no % to show, not a misleading 0.0%.
    sides_header = groups.last.at_css("[data-testid=category-group-header]").text.squish
    expect(sides_header).to include(I18n.t("accounting.food_costs.statuses.no_recipe", locale: :ar))
    expect(sides_header).not_to include("0.0%")
    # The switch survives moving to another tab and back, and Apply.
    expect(doc.at_css("[data-testid=tab-review]")["href"]).to include("view=grouped")
    expect(doc.css("turbo-frame#food_cost_tab input[type=hidden][name=view]").map { |i| i["value"] }).to eq(%w[grouped])
  end

  it "exports CSV" do
    get admin_accounting_food_costs_path(range.merge(format: :csv))

    csv = CSV.parse(response.body, headers: true)
    burger = csv.find { |r| r["item"] == "Burger" }
    expect(burger["status"]).to eq("over")
    expect(burger["target_pct"]).to eq("25.0")
    expect(burger["above_target"]).to eq("12.00")
  end
end
