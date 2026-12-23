# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin menu item show page", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let!(:location) { create(:location, company: company, name: "Downtown") }
  let!(:beef) { create(:ingredient, company: company, name: "Beef", unit: "kg", cost_per_unit_cents: 30_000) }
  let!(:sandwich) { create(:menu_item, company: company, name: "Old School", code: "SAN-001", base_price_cents: 10_000) }
  let!(:size) { ModifierGroup.create!(company: company, name: "Size", required: true) }
  let!(:double) { size.modifiers.create!(company: company, name: "Double", price_adjustment_cents: 3_000) }
  let(:frame) { { "Turbo-Frame" => Admin::MenuItemsController::TAB_FRAME } }

  before do
    sign_in owner
    Recipe.create!(menu_item: sandwich, ingredient: beef, quantity_used: 0.1, unit: "kg")
    MenuItemModifierGroup.create!(menu_item: sandwich, modifier_group: size, position: 0)
    sandwich.location_menu_items.create!(location: location, available: true, price_override_cents: 12_000)
  end

  it "renders the shell with the tab frame" do
    get admin_menu_item_path(sandwich)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Old School", "SAN-001", %(id="#{Admin::MenuItemsController::TAB_FRAME}"))
  end

  it "has no Edit button: the tabs are where the item is edited" do
    get admin_menu_item_path(sandwich)
    expect(Nokogiri::HTML(response.body).css(%(a[href="#{edit_admin_menu_item_path(sandwich)}"]))).to be_empty
    get edit_admin_menu_item_path(sandwich)
    expect(response).to redirect_to(admin_menu_item_path(sandwich))
  end

  it "edits the details on the Details tab, next to the branches" do
    get admin_menu_item_path(sandwich), headers: frame
    doc = Nokogiri::HTML(response.body)
    form = doc.at_css(%(form[action="#{admin_menu_item_path(sandwich)}"][data-turbo-frame="_top"]))
    expect(form.at_css("input[name='menu_item[name]']")["value"]).to eq("Old School")
    # Price takes Arabic-Indic digits.
    expect(form.at_css("input[name='menu_item[base_price_pounds]'][data-controller='arabic-numerals']")).to be_present
    expect(form.at_css("input[name='menu_item[modifier_group_ids][]']")).to be_nil
    expect(doc.text.squish).to include("Downtown", "120.00")
  end

  it "lists every branch, not the central kitchen, with a switch that saves inside the tab" do
    mall = create(:location, company: company, name: "Mall")
    create(:location, company: company, name: "Kitchen", location_type: "central_kitchen")
    get admin_menu_item_path(sandwich), headers: frame
    rows = Nokogiri::HTML(response.body).css("tr[data-branch]")
    expect(rows.map { |tr| tr["data-branch"] }).to contain_exactly("Downtown", "Mall")
    mall_row = rows.find { |tr| tr["data-branch"] == "Mall" }
    expect(mall_row.at_css("button[role=switch]")["aria-checked"]).to eq("false")
    expect(mall_row.text).to include("100.00") # no row yet: the base price

    patch admin_menu_item_branch_path(sandwich, mall), params: { available: "true" }, headers: frame
    expect(response).to redirect_to(admin_menu_item_path(sandwich))
    expect(mall.location_menu_items.find_by(menu_item: sandwich)).to be_available
    patch admin_menu_item_branch_path(sandwich, location), params: { available: "false" }
    expect(sandwich.location_menu_items.find_by(location: location)).not_to be_available
  end

  it "saves the details back to the item page and leaves the option groups alone" do
    patch admin_menu_item_path(sandwich), params: { menu_item: { name: "New School", base_price_pounds: "125" } }
    expect(response).to redirect_to(admin_menu_item_path(sandwich))
    expect(sandwich.reload.name).to eq("New School")
    expect(sandwich.base_price_cents).to eq(12_500)
    expect(sandwich.modifier_groups).to contain_exactly(size)
  end

  it "previews a picked image at once, on the Details tab and the new page" do
    get admin_menu_item_path(sandwich), headers: frame
    doc = Nokogiri::HTML(response.body)
    field = doc.at_css("[data-controller='image-preview']")
    expect(field.at_css("input[type=file][name='menu_item[image]'][data-image-preview-target='input']")).to be_present
    expect(field.at_css("img[data-image-preview-target='preview']")["class"]).to include("hidden")

    sandwich.image.attach(io: StringIO.new(Rails.root.join("spec/fixtures/files/storefront_product.png").binread), filename: "a.png", content_type: "image/png")
    get admin_menu_item_path(sandwich), headers: frame
    preview = Nokogiri::HTML(response.body).at_css("img[data-image-preview-target='preview']")
    expect(preview["data-existing-src"]).to be_present
    expect(preview["class"]).not_to include("hidden")

    get new_admin_menu_item_path
    expect(Nokogiri::HTML(response.body).at_css("[data-controller='image-preview'] img[data-image-preview-target='preview']")).to be_present
  end

  it "opens the saved image full size and downloads the original, for editors and viewers" do
    get admin_menu_item_path(sandwich), headers: frame
    expect(Nokogiri::HTML(response.body).at_css("a[download]")).to be_nil
    expect(Nokogiri::HTML(response.body).at_css("a[data-image-preview-target='link']")["href"]).to be_nil

    sandwich.image.attach(io: StringIO.new(Rails.root.join("spec/fixtures/files/storefront_product.png").binread), filename: "a.png", content_type: "image/png")

    [true, false].each do |can_edit|
      allow_any_instance_of(MenuItemPolicy).to receive(:update?).and_return(can_edit)
      get admin_menu_item_path(sandwich), headers: frame
      doc = Nokogiri::HTML(response.body)
      expect(doc.css("input[type=file]").any?).to eq(can_edit)

      picture = doc.at_css("a[target=_blank]:has(img)")
      get picture["href"]
      get response.location
      expect(response.headers["Content-Disposition"]).to start_with("inline")

      download = doc.at_css("a[download='a.png']")
      expect(download["aria-label"]).to eq(I18n.t("admin.menu_items.download_image"))
      expect(download["href"]).to include("disposition=attachment")
      get download["href"]
      get response.location
      expect(response.headers["Content-Disposition"]).to start_with("attachment")
      expect(response.body.b).to eq(sandwich.image.download)
    end
  end

  it "draws the Details tab in place with the errors when a save fails" do
    patch admin_menu_item_path(sandwich), params: { menu_item: { name: "" } }
    expect(response).to have_http_status(:unprocessable_entity)
    frame_node = Nokogiri::HTML(response.body).at_css("##{Admin::MenuItemsController::TAB_FRAME}")
    expect(frame_node["src"]).to be_nil
    expect(frame_node.at_css("[role=alert]")).to be_present
  end

  it "ticks the option groups on Options and saves them inside the tab" do
    spice = ModifierGroup.create!(company: company, name: "Spice")
    get admin_menu_item_path(sandwich, tab: "options"), headers: frame
    doc = Nokogiri::HTML(response.body)
    expect(doc.at_css("input[name='menu_item[modifier_group_ids][]'][value='#{size.id}']")["checked"]).to be_present
    expect(doc.at_css("input[name='section'][value='options']")).to be_present

    patch admin_menu_item_path(sandwich), params: { section: "options", menu_item: { modifier_group_ids: ["", spice.id] } }
    expect(response).to redirect_to(admin_menu_item_path(sandwich, tab: "options"))
    expect(sandwich.reload.modifier_groups).to contain_exactly(spice)
  end

  it "edits the recipe in place on Recipe, with the groups that change it" do
    create(:ingredient, company: company, name: "Bun", unit: "pieces") # something left to add
    mall = create(:location, company: company, name: "Mall", food_cost_target_pct: 25)
    sandwich.location_menu_items.create!(location: mall, available: true)
    off = create(:location, company: company, name: "Airport")
    sandwich.location_menu_items.create!(location: off, available: false)
    get admin_menu_item_path(sandwich, tab: "recipe", edit: 1), headers: frame
    doc = Nokogiri::HTML(response.body)
    recipe = sandwich.recipes.sole
    line_form = %(form[action="#{admin_menu_item_recipe_path(sandwich, recipe)}"])
    expect(doc.at_css("#{line_form} input[name='recipe[quantity_used]']")["value"]).to eq("0.1")
    expect(doc.at_css("#{line_form}[data-turbo-confirm]")).to be_present
    expect(doc.at_css(%(form[action="#{admin_menu_item_recipes_path(sandwich)}"]))).to be_present
    # No group has its own recipe yet: the matrix points to the Options tab.
    expect(doc.at_css(%(#recipe-matrix a[href="#{admin_menu_item_path(sandwich, tab: "options")}"]))).to be_present
    # 0.1 kg beef = 30.00, against each selling branch's own price and target;
    # not the branch where it is off sale.
    summary = doc.at_css("[data-recipe-summary]")
    expect(summary.text.squish).to include("30.00")
    expect(summary.css("[data-recipe-branch]").map { |p| p["data-recipe-branch"] })
      .to contain_exactly(location.id.to_s, mall.id.to_s)
    downtown_line = summary.at_css("[data-recipe-branch='#{location.id}']")
    expect(downtown_line.text.squish).to include("Downtown", "120.00", "25.0%", "30%")
    expect(downtown_line.at_css("[data-food-cost-warning]")).to be_nil
    mall_line = summary.at_css("[data-recipe-branch='#{mall.id}']")
    expect(mall_line.text.squish).to include("Mall", "100.00", "30.0%", "25%")
    expect(mall_line.at_css("[data-food-cost-warning]")).to be_present

    patch admin_menu_item_recipe_path(sandwich, recipe), params: { recipe: { quantity_used: "0.15" } }
    expect(response).to redirect_to(admin_menu_item_path(sandwich, tab: "recipe", edit: 1))
    expect(recipe.reload.quantity_used.to_d).to eq(0.15.to_d)

    # The unit changes with the quantity; Save sits with Remove, through the form attribute.
    # One unit: nothing to choose, so the plain chip.
    expect(doc.at_css("select#recipe_unit_#{recipe.id}")).to be_nil
    expect(doc.at_css("button[form='recipe_line_#{recipe.id}'], input[form='recipe_line_#{recipe.id}']")).to be_present
    beef.ingredient_units.create!(unit: "packs", base_units_per_unit: 10, company: company)
    get admin_menu_item_path(sandwich, tab: "recipe", edit: 1), headers: frame
    unit_select = Nokogiri::HTML(response.body).at_css("select#recipe_unit_#{recipe.id}[name='recipe[unit]']")
    expect(unit_select.css("option").map { |o| o["value"] }).to eq(%w[kg packs])
    expect(unit_select.at_css("option[selected]")["value"]).to eq("kg")
    patch admin_menu_item_recipe_path(sandwich, recipe), params: { recipe: { quantity_used: "0.015", unit: "packs" } }
    expect(recipe.reload.unit).to eq("packs")
    expect(recipe.base_quantity_used.to_d).to eq(0.15.to_d)
  end

  it "shows read-only tabs to those who may not edit" do
    allow_any_instance_of(MenuItemPolicy).to receive(:update?).and_return(false)
    MenuItemModifierGroup.find_by(menu_item: sandwich, modifier_group: size).update!(recipe_matrix: true)
    get admin_menu_item_path(sandwich, tab: "recipe"), headers: frame
    doc = Nokogiri::HTML(response.body)
    expect(doc.text.squish).to include("Beef", "Double")
    expect(doc.css("form")).to be_empty

    get admin_menu_item_path(sandwich, tab: "options"), headers: frame
    expect(Nokogiri::HTML(response.body).text.squish).to include("Size", "Double (\u2066+30.00\u2069)")
    # The item's own form is gone; branch switches follow the branch's permission.
    get admin_menu_item_path(sandwich), headers: frame
    expect(Nokogiri::HTML(response.body).css(%(form[action="#{admin_menu_item_path(sandwich)}"]))).to be_empty
  end

  it "shows each option's effect and the full cost with that option on Recipe" do
    allow_any_instance_of(MenuItemPolicy).to receive(:update?).and_return(false)
    # Optional, so an add-on: a required choice is a version of the item instead.
    size.update!(required: false)
    single = size.modifiers.create!(company: company, name: "Single")
    ModifierRecipe.create!(modifier: double, ingredient: beef, quantity: 0.1, unit: "kg")
    mall = create(:location, company: company, name: "Mall", food_cost_target_pct: 45)
    sandwich.location_menu_items.create!(location: mall, available: true)
    get admin_menu_item_path(sandwich, tab: "recipe"), headers: frame
    doc = Nokogiri::HTML(response.body)

    double_row = doc.css("tr").find { |tr| tr.at_css("td")&.text&.strip == "Double" }.text.squish
    single_row = doc.css("tr").find { |tr| tr.at_css("td")&.text&.strip == single.name }.text.squish
    # Base 0.1 kg beef = 30.00; Double adds 0.1 kg = +30.00, so 60.00 in full.
    expect(double_row).to include("+0.1", "Beef", "60.00", "+30.00")
    expect(single_row).to include(I18n.t("admin.menu_items.show.option_effects.no_effect"), "30.00",
      I18n.t("admin.menu_items.show.option_effects.same_as_base"))
    # Per selling branch: its price plus the option's, food cost % = cost / price,
    # flagged against that branch's own target (Downtown 30, Mall 45).
    double_tr = doc.css("tr").find { |tr| tr.at_css("td")&.text&.strip == "Double" }
    price_lines = double_tr.css("[data-option-price] [data-branch]").to_h { |l| [l["data-branch"], l.text.squish] }
    expect(price_lines).to eq(location.id => "Downtown 150.00", mall.id => "Mall 130.00")
    pct_lines = double_tr.css("[data-option-food-cost-pct] [data-branch]").index_by { |l| l["data-branch"] }
    expect(pct_lines[location.id].text.squish).to eq("⚠ 40.0%") # 60 / 150, above 30
    expect(pct_lines[mall.id].text.squish).to eq("⚠ 46.2%")     # 60 / 130, above 45
    expect(single_row).to include("120.00", "25.0%", "100.00", "30.0%")
    expect(single_row).not_to include("⚠")
    # Quantity and unit sit in their own cells so they line up down the table.
    beef_row = doc.css("tr").find { |tr| tr.at_css("td a")&.text == "Beef" }
    expect(beef_row.css("td").map { |td| td.text.squish }.first(2)).to eq(["Beef", "0.1"])
    # No group changes the recipe, so the empty matrix section is not shown.
    expect(doc.at_css("#recipe-matrix")).to be_nil
  end

  it "totals completed sales in the range and lists each line" do
    user = create(:user, company: company, wages_account_code: 2502)
    today = Date.current
    done = create(:order, user: user, company: company, location: location, status: "completed",
      business_date: today, subtotal_cents: 26_000, total_cents: 26_000)
    line = create(:order_item, order: done, menu_item: sandwich, quantity: 2, unit_price_cents: 10_000)
    line.order_item_modifiers.create!(modifier: double, name: "Double", price_adjustment_cents: 3_000)
    open_order = create(:order, user: user, company: company, location: location, status: "submitted",
      business_date: today, subtotal_cents: 10_000, total_cents: 10_000)
    create(:order_item, order: open_order, menu_item: sandwich, quantity: 1, unit_price_cents: 10_000)

    get admin_menu_item_path(sandwich, tab: "sales", start_date: today.iso8601, end_date: today.iso8601, sort: "amount"), headers: frame
    expect(response).to have_http_status(:ok)
    text = Nokogiri::HTML(response.body).text.squish
    expect(text).to include("260.00") # 2 × (100 + 30), the open order left out
    doc = Nokogiri::HTML(response.body)
    choices = doc.at("[data-testid=sales-choices]")
    expect(doc.css("tbody tr").count { |tr| !choices&.ancestors&.include?(tr) && !tr.ancestors.include?(choices) }).to eq(1)
    # Sales by choice: the Double line, its share of the item's units and revenue.
    expect(choices.css("[data-testid=sales-choice]").first.css("td").first(4).map { |td| td.text.squish })
      .to eq(["Double", "2", "100%", "260.00"])
  end

  it "uses the date range saved by the reports, and a one-day drill-down does not replace it" do
    get admin_accounting_usage_reports_path(start_date: "2026-10-01", end_date: "2026-10-31")
    get admin_menu_item_path(sandwich, tab: "sales"), headers: frame
    expect(controller.instance_variable_get(:@sales_from)).to eq(Date.new(2026, 10, 1))
    expect(controller.instance_variable_get(:@sales_to)).to eq(Date.new(2026, 10, 31))

    get admin_menu_item_path(sandwich, tab: "sales", start_date: "2026-10-05", end_date: "2026-10-05", transient_range: "1"), headers: frame
    get admin_accounting_usage_reports_path
    expect(controller.instance_variable_get(:@start_date)).to eq(Date.new(2026, 10, 1))
    expect(controller.instance_variable_get(:@end_date)).to eq(Date.new(2026, 10, 31))
  end

  it "charts units and revenue per day, quiet days as zero" do
    user = create(:user, company: company, wages_account_code: 2502)
    today = Date.current
    done = create(:order, user: user, company: company, location: location, status: "completed",
      business_date: today, subtotal_cents: 20_000, total_cents: 20_000)
    create(:order_item, order: done, menu_item: sandwich, quantity: 2, unit_price_cents: 10_000)

    get admin_menu_item_path(sandwich, tab: "sales", start_date: (today - 2).iso8601, end_date: today.iso8601), headers: frame
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(I18n.t("admin.menu_items.show.sales_chart.title_daily", locale: :ar))
    expect(controller.instance_variable_get(:@sales_chart).units)
      .to eq((today - 2).iso8601 => 0, (today - 1).iso8601 => 0, today.iso8601 => 2.0)
    expect(controller.instance_variable_get(:@sales_chart).revenue[today.iso8601]).to eq(200.0)

    get admin_menu_item_path(sandwich, tab: "sales", start_date: (today - 200).iso8601, end_date: today.iso8601), headers: frame
    expect(response.body).to include(I18n.t("admin.menu_items.show.sales_chart.title_monthly", locale: :ar))
  end

  it "groups the sales table into one row per day" do
    user = create(:user, company: company, wages_account_code: 2502)
    today = Date.current
    yesterday = today - 1
    [[today, 2], [today, 1], [yesterday, 5]].each do |date, qty|
      order = create(:order, user: user, company: company, location: location, status: "completed",
        business_date: date, subtotal_cents: qty * 10_000, total_cents: qty * 10_000)
      create(:order_item, order: order, menu_item: sandwich, quantity: qty, unit_price_cents: 10_000)
    end

    get admin_menu_item_path(sandwich, tab: "sales", group: "day", start_date: yesterday.iso8601, end_date: today.iso8601,
      sort: "quantity", dir: "desc"), headers: frame
    expect(response).to have_http_status(:ok)
    rows = Nokogiri::HTML(response.body).css("tbody tr").map { |tr| tr.css("td").map { |td| td.text.squish } }
    expect(rows.map { |r| r[1..] }).to eq([["1", "5", "500.00"], ["2", "3", "300.00"]])
    total = Nokogiri::HTML(response.body).at("[data-testid=sales-total] tr").css("td").map { |td| td.text.squish }
    expect(total.drop(1)).to eq(["8", "800.00"])
    expect(controller.instance_variable_get(:@sales_pagy).count).to eq(2)
    # The date filter keeps the grouping.
    expect(Nokogiri::HTML(response.body).at_css('input[type=hidden][name=group]')["value"]).to eq("day")

    get admin_menu_item_path(sandwich, tab: "sales", group: "day", start_date: yesterday.iso8601, end_date: today.iso8601,
      sort: "date", dir: "asc"), headers: frame
    rows = Nokogiri::HTML(response.body).css("tbody tr").map { |tr| tr.css("td").last.text.squish }
    expect(rows).to eq(["500.00", "300.00"])
  end

  it "draws no chart when nothing sold" do
    get admin_menu_item_path(sandwich, tab: "sales"), headers: frame
    expect(response.body).not_to include(I18n.t("admin.menu_items.show.sales_chart.title_daily", locale: :ar))
  end

  it "shows the change history" do
    get admin_menu_item_path(sandwich, tab: "history"), headers: frame
    expect(response).to have_http_status(:ok)
  end

  it "links the item's name and code on the list to the show page" do
    get admin_menu_items_path
    links = Nokogiri::HTML(response.body).css(%(a[href="#{admin_menu_item_path(sandwich)}"])).map { |a| a.text.strip }
    expect(links).to include("Old School", "SAN-001")
  end
end
