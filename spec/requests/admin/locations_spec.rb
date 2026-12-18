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
end
