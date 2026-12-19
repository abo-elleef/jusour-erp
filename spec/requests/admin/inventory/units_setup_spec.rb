# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Units setup page", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveJob::TestHelper

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { IngredientCategory.create!(name: "Bread", position: 1, company: company) }
  let(:bag) { Unit.create!(name: "كيس عيش * ١٢", company: company) }
  let!(:bread) do
    Ingredient.create!(name: "Bun", ingredient_category: category, unit: bag,
      reorder_threshold: 1, cost_per_unit_cents: 11_000, quantity_on_hand: 5, company: company)
  end
  let(:piece) { Unit.find_by!(company: company, name: "pieces") }

  before { sign_in owner }

  it "lists the ingredient with the piece and the pack count from its name" do
    get admin_inventory_units_setup_index_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Bun")
    expect(response.body).to include(%(name="rows[#{bread.id}][per_old_unit]"))
    expect(response.body).to match(/value="12"/)
    expect(response.body).to include('data-units-setup-select-target="all"')
    expect(response.body).to include('data-units-setup-select-target="item"')
  end

  describe "an ingredient whose main unit says nothing about its size" do
    let(:carton) { Unit.create!(name: "كرتونة", company: company) }
    let!(:shortening) do
      Ingredient.create!(name: "Shortening", ingredient_category: category, unit: carton,
        reorder_threshold: 1, cost_per_unit_cents: 200_000, quantity_on_hand: 4, company: company)
    end

    it "is listed as optional, unticked, with the size left blank" do
      get admin_inventory_units_setup_index_path
      expect(response.body).not_to include("Shortening")

      %w[optional all].each do |need|
        get admin_inventory_units_setup_index_path(need: need)

        page = Nokogiri::HTML(response.body)
        expect(page.at_css("#approve_#{shortening.id}")["checked"]).to be_nil
        expect(page.at_css("#n_#{shortening.id}")["value"]).to be_blank
        expect(page.css("#unit_#{shortening.id} option[selected]")).to be_empty
      end
    end

    it "converts with the size and unit the owner typed" do
      perform_enqueued_jobs do
        post admin_inventory_units_setup_index_path, params: {
          rows: { shortening.id => { approve: "1", unit: piece.id, per_old_unit: "20" } }
        }
      end

      expect(UnitRebaseRun.last.results.sole).to include("ok" => true)
      shortening.reload
      expect(shortening.unit).to eq("pieces")
      expect(shortening.quantity_on_hand).to eq(80)
      expect(shortening.cost_per_unit_cents).to eq(10_000)
    end

    it "does not list a service" do
      visit = Ingredient.create!(name: "Cleaning visit", ingredient_category: category, unit: carton, company: company)
      visit.update_columns(item_type: "service")

      get admin_inventory_units_setup_index_path(need: "all")

      expect(response.body).not_to include("Cleaning visit")
    end
  end

  it "converts the ticked ingredients in the background" do
    perform_enqueued_jobs do
      post admin_inventory_units_setup_index_path, params: {
        rows: { bread.id => { approve: "1", unit: piece.id, per_old_unit: "١٢" } }
      }
    end

    expect(response).to redirect_to(admin_inventory_units_setup_index_path(run: UnitRebaseRun.last.id))
    run = UnitRebaseRun.last
    expect(run.status).to eq("done")
    expect(run.results.sole).to include("ok" => true, "to" => "pieces")
    bread.reload
    expect(bread.unit).to eq("pieces")
    expect(bread.quantity_on_hand).to eq(60)
  end

  def open_drawer!
    branch = create(:location, company: company, name: "Cafe")
    cashier = create(:user, company: company, role: "cashier", name: "Sayed", all_locations: true)
    till = Treasury.create!(company: company, name: "Till", treasury_type: "cash_drawer",
                            balance_cents: 0, opening_balance_cents: 0)
    CashDrawerSession.create!(company: company, user: cashier, treasury: till, location: branch,
                              session_date: Date.current, opening_float_cents: 0, status: "open")
  end

  def put_on_menu!
    Recipe.create!(menu_item: create(:menu_item, company: company), ingredient: bread, quantity_used: 1)
  end

  it "converts an ingredient no recipe uses while a cash drawer is open" do
    open_drawer!

    get admin_inventory_units_setup_index_path
    expect(response.body).not_to include(%(id="approve_#{bread.id}" disabled))
    expect(response.body).not_to include(I18n.t("inventory.units_setup.row_blocked"))

    perform_enqueued_jobs do
      post admin_inventory_units_setup_index_path, params: {
        rows: { bread.id => { approve: "1", unit: piece.id, per_old_unit: "12" } }
      }
    end

    expect(UnitRebaseRun.last.results.sole).to include("ok" => true)
    expect(bread.reload.unit).to eq("pieces")
  end

  it "holds back an ingredient used in a recipe while a cash drawer is open" do
    open_drawer!
    put_on_menu!

    get admin_inventory_units_setup_index_path
    expect(response.body).to include(I18n.t("inventory.units_setup.row_blocked"))
    expect(response.body).to match(/id="approve_#{bread.id}"[^>]*disabled/)

    post admin_inventory_units_setup_index_path, params: {
      rows: { bread.id => { approve: "1", unit: piece.id, per_old_unit: "12" } }
    }

    expect(flash[:alert]).to include("Bun")
    expect(UnitRebaseRun.count).to eq(0)
    expect(bread.reload.unit).to eq("كيس عيش * ١٢")
  end

  it "stops a recipe ingredient in the job when a drawer opened after the click" do
    put_on_menu!
    post admin_inventory_units_setup_index_path, params: {
      rows: { bread.id => { approve: "1", unit: piece.id, per_old_unit: "12" } }
    }
    open_drawer!

    perform_enqueued_jobs

    expect(UnitRebaseRun.last.results.sole).to include("ok" => false)
    expect(bread.reload.unit).to eq("كيس عيش * ١٢")
  end

  it "names each open drawer so the user knows which to close" do
    drawer = open_drawer!

    get admin_inventory_units_setup_index_path

    expect(response.body).to include("Sayed")
    expect(response.body).to include("Cafe")
    expect(response.body).to include(admin_accounting_cash_drawer_path(drawer))
  end

  it "skips rows that are not ticked" do
    post admin_inventory_units_setup_index_path, params: {
      rows: { bread.id => { approve: "0", unit: piece.id, per_old_unit: "12" } }
    }

    expect(UnitRebaseRun.count).to eq(0)
  end
  it "previews every row without querying per row" do
    carton = Unit.create!(name: "كرتونة", company: company)
    add_bun = lambda do |i|
      ing = Ingredient.create!(name: "Bun #{i}", ingredient_category: category, unit: bag,
        reorder_threshold: 1, cost_per_unit_cents: 11_000, quantity_on_hand: 5, company: company)
      IngredientUnit.create!(ingredient: ing, unit: carton, base_units_per_unit: 4, company: company)
      Recipe.create!(menu_item: create(:menu_item, company: company), ingredient: ing, quantity_used: 1, unit: bag)
    end
    count_queries = lambda do
      count = 0
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        count += 1 unless payload[:name] == "SCHEMA" || payload[:cached]
      end
      get admin_inventory_units_setup_index_path
      ActiveSupport::Notifications.unsubscribe(subscriber)
      count
    end

    add_bun.call(1)
    count_queries.call # warm-up: first-request lookups
    one_row = count_queries.call
    3.times { |i| add_bun.call(i + 2) }
    four_rows = count_queries.call

    expect(response.body).to include("Bun 4")
    expect(four_rows).to eq(one_row)
  end
end
