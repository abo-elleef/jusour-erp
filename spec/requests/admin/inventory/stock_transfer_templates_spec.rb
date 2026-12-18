# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin inventory stock transfer templates", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:user) { create(:user, company: company, role: "owner") }
  let(:kitchen) { create(:location, :central_kitchen, company: company, name: "Kitchen") }
  let(:branch) { create(:location, company: company, name: "Branch") }
  let(:ingredient) { create(:ingredient, company: company, name: "Flour") }

  before do
    Current.company = company
    sign_in user
  end

  def get_tab(template, tab, **params)
    get admin_inventory_stock_transfer_template_path(template, tab: tab, **params),
      headers: { "Turbo-Frame" => Admin::Inventory::StockTransferTemplatesController::TAB_FRAME }
    expect(response).to have_http_status(:ok)
  end

  it "creates a template and boots a new transfer from it" do
    post admin_inventory_stock_transfer_templates_path, params: {
      stock_transfer_template: {
        name: "Weekly restock",
        active: true,
        default_from_location_id: kitchen.id,
        default_to_location_id: branch.id,
        stock_transfer_template_lines_attributes: {
          "0" => { ingredient_id: ingredient.id, default_quantity: 10, unit: ingredient.unit }
        }
      }
    }
    expect(response).to redirect_to(admin_inventory_stock_transfer_template_path(StockTransferTemplate.last))
    template = StockTransferTemplate.last
    expect(template.stock_transfer_template_lines.size).to eq(1)

    get new_admin_inventory_stock_transfer_path(template_id: template.id)
    expect(response).to be_successful
    expect(response.body).to include("Flour")
    expect(response.body).to include("Weekly restock")
    expect(response.body).to include(I18n.t("inventory.stock_transfers.order_limit"))
    expect(response.body).to include(I18n.t("inventory.stock_transfers.counted_quantity"))
    expect(response.body).to include('value="10.0"')
    expect(response.body).to include("[order_limit]")
    expect(response.body).not_to match(/quantity_requested_input"[^>]*value="10/)
    expect(response.body).not_to match(/value="10[^"]*"[^>]*quantity_requested_input/)
  end

  it "allows the same ingredient on multiple template lines" do
    post admin_inventory_stock_transfer_templates_path, params: {
      stock_transfer_template: {
        name: "Duplicate lines ok",
        active: true,
        default_from_location_id: kitchen.id,
        default_to_location_id: branch.id,
        stock_transfer_template_lines_attributes: {
          "0" => { ingredient_id: ingredient.id, default_quantity: 5, unit: ingredient.unit, position: 0 },
          "1" => { ingredient_id: ingredient.id, default_quantity: 10, unit: ingredient.unit, position: 1 }
        }
      }
    }

    expect(response).to redirect_to(admin_inventory_stock_transfer_template_path(StockTransferTemplate.last))
    template = StockTransferTemplate.last
    expect(template.stock_transfer_template_lines.map(&:ingredient_id)).to eq([ingredient.id, ingredient.id])
  end

  it "show page supports sorting and highlights repeated ingredients" do
    template = StockTransferTemplate.create!(
      company: company, name: "Dupes", active: false,
      default_from_location: kitchen, default_to_location: branch
    )
    other = create(:ingredient, company: company, name: "Zucchini")
    StockTransferTemplateLine.create!(
      stock_transfer_template: template, ingredient: ingredient, default_quantity: 5, position: 0
    )
    StockTransferTemplateLine.create!(
      stock_transfer_template: template, ingredient: ingredient, default_quantity: 10, position: 1
    )
    StockTransferTemplateLine.create!(
      stock_transfer_template: template, ingredient: other, default_quantity: 3, position: 2
    )
    template.update!(active: true)

    get_tab(template, "items", sort: "ingredient")
    expect(response).to be_successful
    expect(response.body).to include(I18n.t("inventory.stock_transfer_templates.repeated"))
    expect(response.body).to include(admin_inventory_ingredient_path(ingredient))

    get_tab(template, "items", grouped: 1, sort: "order_limit", dir: "desc")
    expect(response).to be_successful
    expect(response.body).to include(I18n.t("inventory.stock_transfers.group_by_category"))
  end

  describe "the list" do
    def template(name, item: ingredient, active: true)
      StockTransferTemplate.create!(
        company: company, name: name, active: active,
        default_from_location: kitchen, default_to_location: branch,
        stock_transfer_template_lines_attributes: [{ ingredient_id: item.id, default_quantity: 5 }]
      )
    end

    def listed
      Nokogiri::HTML(response.body).css("tbody tr td:nth-child(2)").map { |td| td.text.strip }
    end

    let(:milk) { create(:ingredient, company: company, name: "Milk") }
    let!(:weekly) { template("Weekly") }
    let!(:daily) { template("Daily", item: milk) }
    let!(:old) { template("Old list", active: false) }

    it "opens on active templates and switches to inactive or all" do
      get admin_inventory_stock_transfer_templates_path
      expect(listed).to eq(%w[Daily Weekly])

      get admin_inventory_stock_transfer_templates_path(status: "inactive")
      expect(listed).to eq(["Old list"])

      get admin_inventory_stock_transfer_templates_path(status: "all")
      expect(listed).to eq(["Daily", "Old list", "Weekly"])
    end

    it "searches by template name and by item" do
      get admin_inventory_stock_transfer_templates_path(q: "week")
      expect(listed).to eq(["Weekly"])

      get admin_inventory_stock_transfer_templates_path(q: "milk")
      expect(listed).to eq(["Daily"])

      get admin_inventory_stock_transfer_templates_path(q: "100%")
      expect(listed).to be_empty
      expect(response.body).to include(I18n.t("inventory.stock_transfer_templates.none_found"))
    end

    it "sorts by last use, ignoring drafts and cancelled transfers" do
      create(:stock_transfer, :completed, company: company, from_location: kitchen, to_location: branch, requested_by: user, stock_transfer_template: weekly, transferred_on: 3.days.ago.to_date)
      create(:stock_transfer, company: company, from_location: kitchen, to_location: branch, requested_by: user, stock_transfer_template: weekly, status: "cancelled", transferred_on: Date.current)
      create(:stock_transfer, :draft, company: company, from_location: kitchen, to_location: branch, requested_by: user, stock_transfer_template: daily, transferred_on: Date.current)

      get admin_inventory_stock_transfer_templates_path(sort: "last_used", dir: "desc")

      expect(listed).to eq(%w[Weekly Daily])
      expect(response.body).to include(I18n.l(3.days.ago.to_date, format: :long))
      expect(response.body).to include(I18n.t("inventory.stock_transfer_templates.never_used"))
    end

    it "asks before copying and before deleting" do
      [admin_inventory_stock_transfer_templates_path, admin_inventory_stock_transfer_template_path(weekly)].each do |path|
        get path
        confirms = Nokogiri::HTML(response.body).css("form[data-turbo-confirm]").map { |f| f["data-turbo-confirm"] }
        expect(confirms).to include(
          I18n.t("inventory.stock_transfer_templates.duplicate_confirm", name: "Weekly"),
          I18n.t("inventory.stock_transfer_templates.delete_confirm", name: "Weekly")
        )
      end
    end

    it "deletes a template, keeps its transfers and returns to the same list" do
      transfer = create(:stock_transfer, :completed, company: company, from_location: kitchen, to_location: branch, requested_by: user, stock_transfer_template: old)

      delete admin_inventory_stock_transfer_template_path(old, status: "inactive", q: "old")

      expect(response).to redirect_to(admin_inventory_stock_transfer_templates_path(status: "inactive", q: "old"))
      expect(StockTransferTemplate.exists?(old.id)).to be(false)
      expect(transfer.reload.stock_transfer_template_id).to be_nil
    end

    it "offers no copy, edit or delete to someone who only views stock" do
      allow_any_instance_of(InventoryPolicy).to receive(:transfer?).and_return(false)
      get admin_inventory_stock_transfer_templates_path
      expect(listed).to eq(%w[Daily Weekly])
      expect(response.body).not_to include(duplicate_admin_inventory_stock_transfer_template_path(weekly))
      expect(response.body).not_to include(edit_admin_inventory_stock_transfer_template_path(weekly))
    end

    it "shows stock at both ends, the item's own kitchen and the latest transfers" do
      lab = create(:location, :central_kitchen, company: company, name: "Lab")
      milk.update!(supply_location: lab)
      weekly.stock_transfer_template_lines.create!(ingredient: milk, default_quantity: 2)
      { [ingredient, kitchen] => 41, [ingredient, branch] => 7, [milk, lab] => 63, [milk, kitchen] => 88 }.each do |(item, place), quantity|
        IngredientLocation.find_or_initialize_by(ingredient: item, location: place).update!(quantity_on_hand: quantity)
      end
      transfer = create(:stock_transfer, :completed, company: company, from_location: kitchen, to_location: branch, requested_by: user, stock_transfer_template: weekly)

      get_tab(weekly, "items")

      rows = Nokogiri::HTML(response.body).css("tbody").first.css("tr").map { |tr| tr.css("td").map { |td| td.text.squish } }
      expect(rows[0][4]).to include("41")
      expect(rows[0][5]).to include("7")
      expect(rows[1][4]).to include("63", "Lab")
      expect(rows[1][4]).not_to include("88")
      expect(response.body).not_to include(transfer.transfer_number)

      get_tab(weekly, "transfers")
      expect(response.body).to include(transfer.transfer_number)
    end

    it "opens as a shell with counts and loads each tab on its own" do
      create(:stock_transfer, :completed, company: company, from_location: kitchen, to_location: branch, requested_by: user, stock_transfer_template: weekly)

      get admin_inventory_stock_transfer_template_path(weekly)
      page = Nokogiri::HTML(response.body)
      expect(page.css("turbo-frame#stock_transfer_template_tab nav a").map { |a| a.text.squish }).to eq([
        I18n.t("inventory.stock_transfer_templates.tabs.overview"),
        "#{I18n.t("inventory.stock_transfer_templates.tabs.items")}1",
        "#{I18n.t("inventory.stock_transfer_templates.tabs.transfers")}1"
      ])
      expect(response.body).not_to include("Flour")

      get_tab(weekly, "overview")
      expect(response.body).to include("Kitchen", "Branch", I18n.l(Date.current, format: :long),
        I18n.t("inventory.stock_transfer_templates.active"))
      expect(response.body).not_to include(I18n.t("inventory.stock_transfer_templates.needs_attention"))

      get_tab(daily, "transfers")
      expect(response.body).to include(I18n.t("inventory.stock_transfer_templates.no_transfers"))
    end

    it "is named and linked on the transfers made from it" do
      attrs = { company: company, from_location: kitchen, to_location: branch, requested_by: user }
      link = %(href="#{admin_inventory_stock_transfer_template_path(weekly)}")

      get admin_inventory_stock_transfer_path(create(:stock_transfer, **attrs, stock_transfer_template: weekly))
      expect(response.body).to include(link, "Weekly")

      get admin_inventory_stock_transfer_path(create(:stock_transfer, **attrs))
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(I18n.t("inventory.stock_transfers.built_from_template"))
    end

    it "names the item whose unit is gone when a copy fails, and marks its line" do
      crate = Unit.find_or_create_by!(company: company, name: "crate")
      weekly.stock_transfer_template_lines.first.update_column(:unit_id, crate.id)

      expect { post duplicate_admin_inventory_stock_transfer_template_path(weekly) }.not_to change(StockTransferTemplate, :count)

      expect(flash[:alert]).to include("Flour")
      %w[overview items].each do |tab|
        get_tab(weekly, tab)
        expect(response.body).to include(I18n.t("inventory.stock_transfer_templates.unit_unavailable"))
      end
    end

    it "shows stock in the line's own unit" do
      bag = Unit.find_or_create_by!(company: company, name: "bag")
      ingredient.ingredient_units.create!(unit: bag.name, base_units_per_unit: 14)
      StockTransferTemplateLine.find_by!(stock_transfer_template_id: weekly.id).update!(unit: bag.name)
      IngredientLocation.find_or_initialize_by(ingredient: ingredient, location: kitchen).update!(quantity_on_hand: 630)

      get_tab(weekly, "items")

      expect(Nokogiri::HTML(response.body).css("tbody").first.css("tr td")[4].text.squish).to eq("45")
    end
  end
end
