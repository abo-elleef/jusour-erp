# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Locations", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:manager) { create(:user, :manager, company: company) }
  let(:cashier) { create(:user, company: company) }

  before { Current.company = company }

  describe "GET /admin/locations" do
    context "as owner" do
      before { sign_in owner }

      it "lists locations" do
        create(:location, company: company, name: "Branch 1")
        create(:location, :central_kitchen, company: company)

        get admin_locations_path

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Branch 1")
        expect(response.body).to include("Central Kitchen")
      end

      it "shows each location on one row with its own figures and links" do
        busy = create(:location, company: company, name: "Busy Branch", address: "5 Nile St", phone: "010 1234")
        quiet = create(:location, company: company, name: "Quiet Branch", active: false)
        2.times { create(:ingredient_location, location: busy, ingredient: create(:ingredient, company: company)) }
        create(:location_menu_item, location: busy, menu_item: create(:menu_item, company: company))

        get admin_locations_path

        rows = Nokogiri::HTML(response.body).css("[data-testid=locations] tbody tr").index_by { |tr| tr.at_css("a").text.strip }
        busy_row = rows.fetch("Busy Branch")
        expect(busy_row.at_css("a")["href"]).to eq(admin_location_path(busy))
        expect(busy_row.at_css("a[href='#{admin_location_ingredients_path(busy)}']").text).to eq("2")
        expect(busy_row.at_css("a[href='#{admin_location_menu_items_path(busy)}']").text).to eq("1")
        expect(busy_row.text).to include("5 Nile St", "010 1234")
        expect(busy_row.text).not_to include(I18n.t("admin.locations.inactive"))

        quiet_row = rows.fetch("Quiet Branch")
        expect(quiet_row.text).to include(I18n.t("admin.locations.inactive"))
        expect(quiet_row.at_css("a[href='#{admin_location_ingredients_path(quiet)}']").text).to eq("0")
        expect(quiet_row.at_css("form[action='#{admin_location_path(quiet)}']")).to be_present
      end
    end

    context "as manager" do
      before { sign_in manager }

      it "offers editing but not deleting or adding" do
        location = create(:location, company: company)

        get admin_locations_path

        page = Nokogiri::HTML(response.body)
        expect(page.at_css("a[href='#{edit_admin_location_path(location)}']")).to be_present
        expect(page.at_css("form[action='#{admin_location_path(location)}']")).to be_nil
        expect(page.at_css("a[href='#{new_admin_location_path}']")).to be_nil
      end
    end

    context "as cashier" do
      before { sign_in cashier }

      it "redirects to POS" do
        get admin_locations_path
        expect(response).to redirect_to(pos_path)
      end
    end
  end

  describe "GET /admin/locations/:id" do
    before { sign_in owner }

    it "shows location details with stock and menu items" do
      location = create(:location, company: company, name: "Downtown Branch")
      ingredient = create(:ingredient, company: company)
      create(:ingredient_location, location: location, ingredient: ingredient, quantity_on_hand: 8.0)
      menu_item = create(:menu_item, company: company)
      create(:location_menu_item, location: location, menu_item: menu_item, available: true)

      get admin_location_path(location)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Downtown Branch")
    end
  end

  describe "POST /admin/locations" do
    before { sign_in owner }

    it "creates a branch location" do
      post admin_locations_path, params: {
        location: {
          name: "East Branch",
          location_type: "branch",
          address: "123 Main St",
          active: true
        }
      }

      location = Location.last
      expect(location.name).to eq("East Branch")
      expect(location.branch?).to be true
      expect(response).to redirect_to(admin_location_path(location))
    end

    it "creates a central kitchen" do
      post admin_locations_path, params: {
        location: {
          name: "Main Kitchen",
          location_type: "central_kitchen",
          active: true
        }
      }

      location = Location.last
      expect(location.central_kitchen?).to be true
    end

    it "rejects duplicate names within same company" do
      create(:location, company: company, name: "Branch 1")

      post admin_locations_path, params: {
        location: { name: "Branch 1", location_type: "branch" }
      }

      expect(response).to have_http_status(:unprocessable_entity)
    end

    context "as manager" do
      before { sign_in manager }

      it "is not authorized to create" do
        post admin_locations_path, params: {
          location: { name: "New Branch", location_type: "branch" }
        }
        expect(response).to have_http_status(:redirect)
      end
    end
  end

  describe "PATCH /admin/locations/:id" do
    before { sign_in owner }

    it "updates the location" do
      location = create(:location, company: company, name: "Old Name")

      patch admin_location_path(location), params: {
        location: { name: "New Name", location_type: "branch", active: true }
      }

      expect(location.reload.name).to eq("New Name")
      expect(response).to redirect_to(admin_location_path(location))
    end

    it "can deactivate a location" do
      location = create(:location, company: company, active: true)

      patch admin_location_path(location), params: {
        location: { name: location.name, location_type: location.location_type, active: false }
      }

      expect(location.reload.active).to be false
    end

    it "sets the drawer over/short alert limit, and blank resets it to 1,000" do
      location = create(:location, company: company)
      expect(location.cash_variance_alert_cents).to eq(100_000)

      get edit_admin_location_path(location)
      expect(response.body).to include("location[cash_variance_alert_pounds]")

      patch admin_location_path(location), params: { location: { cash_variance_alert_pounds: "250" } }
      expect(location.reload.cash_variance_alert_cents).to eq(25_000)

      patch admin_location_path(location), params: { location: { cash_variance_alert_pounds: "" } }
      expect(location.reload.cash_variance_alert_cents).to eq(100_000)
    end

    it "turns blind drawer closing on, off by default" do
      location = create(:location, company: company)
      expect(location.blind_drawer_close).to be(false)

      get edit_admin_location_path(location)
      expect(response.body).to include("location[blind_drawer_close]")

      patch admin_location_path(location), params: { location: { blind_drawer_close: "1" } }
      expect(location.reload.blind_drawer_close).to be(true)
    end

    it "sets the food cost target, refuses one out of range, and blank resets it to 30" do
      location = create(:location, company: company)
      expect(location.food_cost_target_pct).to eq(30)

      get edit_admin_location_path(location)
      expect(response.body).to include("location[food_cost_target_pct]")

      patch admin_location_path(location), params: { location: { food_cost_target_pct: "32.5" } }
      expect(location.reload.food_cost_target_pct).to eq(32.5)

      patch admin_location_path(location), params: { location: { food_cost_target_pct: "120" } }
      expect(location.reload.food_cost_target_pct).to eq(32.5)

      patch admin_location_path(location), params: { location: { food_cost_target_pct: "" } }
      expect(location.reload.food_cost_target_pct).to eq(30)
    end

    it "turns the register's Most sold row on and off" do
      location = create(:location, company: company)
      expect(location.pos_top_sellers_enabled).to be false

      get edit_admin_location_path(location)
      expect(response.body).to include("location[pos_top_sellers_enabled]")

      patch admin_location_path(location), params: { location: { pos_top_sellers_enabled: "1" } }
      expect(location.reload.pos_top_sellers_enabled).to be true

      patch admin_location_path(location), params: { location: { pos_top_sellers_enabled: "0" } }
      expect(location.reload.pos_top_sellers_enabled).to be false
    end

    it "turns the online menu's Most sold row on and saves pinned items in order" do
      location = create(:location, company: company)
      first = create(:menu_item, company: company, name: "Pin One")
      second = create(:menu_item, company: company, name: "Pin Two")
      [first, second].each { |item| create(:location_menu_item, location: location, menu_item: item, available: true) }

      get edit_admin_location_path(location)
      expect(response.body).to include("location[online_top_sellers_enabled]").and include("Pin One")

      patch admin_location_path(location), params: {
        location: { online_top_sellers_enabled: "1", top_seller_pinned_item_ids: ["", second.id, first.id, second.id] }
      }
      location.reload
      expect(location.online_top_sellers_enabled).to be true
      expect(location.top_seller_pinned_item_ids).to eq([second.id, first.id])

      patch admin_location_path(location), params: { location: { top_seller_pinned_item_ids: [""] } }
      expect(location.reload.top_seller_pinned_item_ids).to eq([])
    end

    it "refuses more pins than the row holds" do
      location = create(:location, company: company)
      ids = create_list(:menu_item, Location::TOP_SELLERS_ROW_SIZE + 1, company: company).map(&:id)

      patch admin_location_path(location), params: { location: { top_seller_pinned_item_ids: ids } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(location.reload.top_seller_pinned_item_ids).to eq([])
    end

    it "switches freeing a table on payment off and back on" do
      location = create(:location, company: company)
      expect(location.free_table_on_payment).to be true

      get edit_admin_location_path(location)
      expect(response.body).to include("location[free_table_on_payment]")

      patch admin_location_path(location), params: { location: { free_table_on_payment: "0" } }
      expect(location.reload.free_table_on_payment).to be false

      patch admin_location_path(location), params: { location: { free_table_on_payment: "1" } }
      expect(location.reload.free_table_on_payment).to be true
    end

    it "switches the compulsory delivery area on and off (off by default)" do
      location = create(:location, company: company)
      expect(location.require_delivery_area).to be false

      get edit_admin_location_path(location)
      expect(response.body).to include("location[require_delivery_area]")

      patch admin_location_path(location), params: { location: { require_delivery_area: "1" } }
      expect(location.reload.require_delivery_area).to be true

      patch admin_location_path(location), params: { location: { require_delivery_area: "0" } }
      expect(location.reload.require_delivery_area).to be false
    end
  end

  describe "DELETE /admin/locations/:id" do
    before { sign_in owner }

    it "destroys the location" do
      location = create(:location, company: company)

      expect {
        delete admin_location_path(location)
      }.to change(Location, :count).by(-1)

      expect(response).to redirect_to(admin_locations_path)
    end

    it "offers to move the records when the location has accounting history" do
      location = create(:location, company: company)
      JournalEntry.create!(company: company, created_by: owner, date: Date.current,
                           entry_number: "JE-1", description: "Daily close", location: location)

      expect { delete admin_location_path(location) }.not_to change(Location, :count)

      expect(response).to redirect_to(new_admin_location_merge_path(location))
      expect(flash[:alert]).to eq(I18n.t("admin.locations.delete_blocked", name: location.name))
    end
  end

  describe "the tabbed form" do
    before { sign_in owner }

    let(:branch) { create(:location, company: company) }

    def open_tabs
      Nokogiri::HTML(response.body).css("[data-tab-panel]").reject { |panel| panel.has_attribute?("hidden") }
              .map { |panel| panel["data-tab-panel"] }
    end

    it "opens on the details and keeps every tab's fields in the one form" do
      get edit_admin_location_path(branch)

      expect(open_tabs).to eq(%w[details])
      names = Nokogiri::HTML(response.body).css("form [name^='location[']").map { |field| field["name"] }
      expect(names).to include("location[name]", "location[deposit_treasury_id]", "location[edit_orders_pin]",
        "location[void_orders_pin]", "location[discount_pin]", "location[table_count]",
        "location[online_ordering_enabled]", "location[top_seller_pinned_item_ids][]")
    end

    it "opens the tab the link asks for, and ignores one that does not exist" do
      get edit_admin_location_path(branch, tab: "cash")
      expect(open_tabs).to eq(%w[cash])

      get edit_admin_location_path(branch, tab: "nope")
      expect(open_tabs).to eq(%w[details])
    end

    {
      "details" => { name: "" },
      "cash" => { food_cost_target_pct: "150" },
      "register" => { void_orders_pin: "12" },
      "tables" => { table_service: "1", table_count: "" },
      "online" => { online_open_time: "18:00", online_close_time: "" }
    }.each do |tab, attributes|
      it "opens the #{tab} tab when the save is refused there" do
        patch admin_location_path(branch), params: { location: attributes }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(open_tabs).to eq([tab])
      end
    end

    it "gives a central kitchen only the tabs that apply to it" do
      get edit_admin_location_path(create(:location, company: company, location_type: "central_kitchen"))

      tabs = Nokogiri::HTML(response.body).css("[data-tab-panel]").map { |panel| panel["data-tab-panel"] }
      expect(tabs).to eq(%w[details cash])
      expect(response.body).to include("location[default_production_location]")
    end
  end

  it "links the location page to the location's own pages in both languages" do
    sign_in owner
    branch = create(:location, company: company)

    %w[en ar].each do |locale|
      get admin_location_path(branch, locale: locale)

      links = Nokogiri::HTML(response.body).css("[data-testid='location-pages'] a").map { |link| link["href"].split("?").first }
      expect(links).to eq([admin_location_menu_items_path(branch), admin_location_ingredients_path(branch),
                           admin_inventory_stock_transfers_path, admin_location_delivery_areas_path(branch)])
      expect(response.body).to include(edit_admin_location_path(branch, tab: "cash"))
      expect(response.body).not_to include("translation missing", "translation_missing")
    end
  end
end
