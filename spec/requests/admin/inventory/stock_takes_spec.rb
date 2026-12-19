# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Inventory::StockTakes", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:kitchen) { create(:location, :central_kitchen, company: company, name: "Central Kitchen") }
  let(:branch) { create(:location, company: company, name: "Branch A") }
  let(:ingredient) { create(:ingredient, company: company, ingredient_category: category, quantity_on_hand: 0) }

  before do
    Current.company = company
    sign_in owner
  end

  describe "POST quick_count" do
    let(:back) { "/admin/accounting/ingredient_usage_reports?ingredient_id=x" }

    def count!(quantity, **extra)
      post quick_count_admin_inventory_stock_takes_path, params: {
        location_id: branch.id, ingredient_id: ingredient.id, counted_quantity: quantity,
        counted_unit: ingredient.unit, return_to: back
      }.merge(extra)
    end

    it "sets stock to what was found at once and keeps the count" do
      create(:ingredient_location, location: branch, ingredient: ingredient, quantity_on_hand: 50)

      expect { count!("48", reason: "waste_not_logged", note: "2 dropped") }.to change(StockTake, :count).by(1)

      expect(response).to redirect_to(back)
      expect(flash[:notice]).to include("48", "-2")
      take = StockTake.last
      expect(take).to have_attributes(status: "completed", location: branch, items_hand_picked: true)
      item = take.stock_take_items.sole
      expect([item.reason, item.note]).to eq(["waste_not_logged", "2 dropped"])
      expect([item.expected_quantity.to_d, item.counted_quantity.to_d, item.variance.to_d]).to eq([50, 48, -2])
      adj = StockAdjustment.find_by!(source: take)
      expect([adj.adjustment_type, adj.quantity_delta.to_d]).to eq(["cycle_count_correction", -2])
      expect(IngredientLocation.find_by(location: branch, ingredient: ingredient).quantity_on_hand.to_d).to eq(48)
    end

    it "refuses a difference without a reason, keeping what was typed" do
      create(:ingredient_location, location: branch, ingredient: ingredient, quantity_on_hand: 50)
      expect { count!("48", note: "shelf B") }.not_to change(StockTake, :count)
      expect(response).to redirect_to(back)
      expect(flash[:alert]).to eq(I18n.t("inventory.stock_takes.quick_count.reason_required", locale: :ar))
      expect(flash[:quick_count]).to include("counted_quantity" => "48", "note" => "shelf B")
      expect(IngredientLocation.find_by(location: branch, ingredient: ingredient).quantity_on_hand.to_d).to eq(50)
    end

    it "refuses an unknown reason" do
      create(:ingredient_location, location: branch, ingredient: ingredient, quantity_on_hand: 50)
      expect { count!("48", reason: "aliens") }.not_to change(StockTake, :count)
    end

    it "drops the reason when the count matches" do
      create(:ingredient_location, location: branch, ingredient: ingredient, quantity_on_hand: 5)
      count!("5", reason: "miscount")
      expect(StockTake.last.stock_take_items.sole.reason).to be_nil
    end

    it "keeps a matching count without moving stock" do
      create(:ingredient_location, location: branch, ingredient: ingredient, quantity_on_hand: 5)
      expect { count!("5") }.to change(StockTake, :count).by(1).and change(StockAdjustment, :count).by(0)
      expect(StockTake.last.status).to eq("completed")
    end

    it "accepts Arabic-Indic digits" do
      create(:ingredient_location, location: branch, ingredient: ingredient, quantity_on_hand: 5)
      count!("٣", reason: "miscount")
      expect(StockTake.last.stock_take_items.sole.counted_quantity.to_d).to eq(3)
    end

    it "refuses a blank or negative count" do
      expect { count!("") }.not_to change(StockTake, :count)
      expect { count!("-1") }.not_to change(StockTake, :count)
      expect(response).to redirect_to(back)
      expect(flash[:alert]).to be_present
    end

    it "refuses while a stock take is open at the branch" do
      StockTake.create!(user: owner, location: branch, status: "in_progress")
      expect { count!("3") }.to change(StockTake, :count).by(0)
      expect(flash[:alert]).to eq(I18n.t("inventory.stock_takes.index.already_in_progress", locale: :ar))
    end

    it "never redirects off the site" do
      count!("", return_to: "https://evil.example/x")
      expect(response).to redirect_to(new_admin_inventory_stock_take_path)
    end

    it "counts on the business day: a count after midnight belongs to the day that just ended" do
      create(:ingredient_location, location: branch, ingredient: ingredient, quantity_on_hand: 10)
      travel_to(Time.zone.local(2026, 11, 22, 1, 30)) { count!("9", reason: "unknown") } # before the 06:00 day start

      take = StockTake.last
      expect(take.business_date).to eq(Date.new(2026, 11, 21))
      rows = StockAdjustment.where(source: take)
      expect(rows.on_business_days(Date.new(2026, 11, 21), Date.new(2026, 11, 21)).count).to eq(1)
      expect(rows.on_business_days(Date.new(2026, 11, 22), Date.new(2026, 11, 22)).count).to eq(0)
    end
  end

  describe "POST create" do
    it "requires a location" do
      expect {
        post admin_inventory_stock_takes_path, params: { notes: "x" }
      }.not_to change(StockTake, :count)
      expect(flash[:alert]).to be_present
    end

    it "seeds items from the location's stock with per-location expected quantities" do
      create(:ingredient_location, location: kitchen, ingredient: ingredient, quantity_on_hand: 12.0)
      # An ingredient stocked only at the branch must not appear in a kitchen count.
      other = create(:ingredient, company: company, ingredient_category: category)
      create(:ingredient_location, location: branch, ingredient: other, quantity_on_hand: 5.0)

      post admin_inventory_stock_takes_path, params: { location_id: kitchen.id }

      take = StockTake.last
      expect(take.location).to eq(kitchen)
      expect(take.stock_take_items.map(&:ingredient)).to eq([ingredient])
      expect(take.stock_take_items.first.expected_quantity.to_d).to eq(12.0)
    end

    it "keeps an all_locations ingredient but excludes one restricted away from this location" do
      create(:ingredient_location, location: kitchen, ingredient: ingredient, quantity_on_hand: 12.0)
      restricted = create(:ingredient, company: company, ingredient_category: category,
        all_locations: false, restricted_location_ids: [branch.id])
      create(:ingredient_location, location: kitchen, ingredient: restricted, quantity_on_hand: 3.0)

      post admin_inventory_stock_takes_path, params: { location_id: kitchen.id }

      take = StockTake.last
      expect(take.stock_take_items.map(&:ingredient)).to eq([ingredient])
    end

    it "optionally limits items to ingredients whose main vendor is the chosen one" do
      supplier = Supplier.create!(company: company, name: "Metro Foods")
      other_supplier = Supplier.create!(company: company, name: "Other Vendor")
      linked = create(:ingredient, company: company, ingredient_category: category, name: "Linked")
      unlinked = create(:ingredient, company: company, ingredient_category: category, name: "Unlinked")
      create(:ingredient_location, location: kitchen, ingredient: linked, quantity_on_hand: 4.0)
      create(:ingredient_location, location: kitchen, ingredient: unlinked, quantity_on_hand: 7.0)
      SupplierIngredient.create!(supplier: supplier, ingredient: linked, price_cents: 100, preferred: true)
      SupplierIngredient.create!(supplier: supplier, ingredient: unlinked, price_cents: 100)
      SupplierIngredient.create!(supplier: other_supplier, ingredient: unlinked, price_cents: 100, preferred: true)

      post admin_inventory_stock_takes_path, params: { location_id: kitchen.id, supplier_id: supplier.id }

      take = StockTake.last
      expect(take.supplier).to eq(supplier)
      expect(take.stock_take_items.map(&:ingredient)).to eq([linked])
      expect(take.stock_take_items.first.expected_quantity.to_d).to eq(4.0)
    end

    describe "only items with stock" do
      let!(:stocked) { create(:ingredient, company: company, ingredient_category: category, name: "Stocked") }
      let!(:empty) { create(:ingredient, company: company, ingredient_category: category, name: "Empty") }
      let!(:negative) { create(:ingredient, company: company, ingredient_category: category, name: "Negative") }

      before do
        create(:ingredient_location, location: kitchen, ingredient: stocked, quantity_on_hand: 4.0)
        create(:ingredient_location, location: kitchen, ingredient: empty, quantity_on_hand: 0)
        create(:ingredient_location, location: kitchen, ingredient: negative, quantity_on_hand: -2.5)
      end

      it "leaves out zero balances but keeps negative ones" do
        post admin_inventory_stock_takes_path, params: { location_id: kitchen.id, with_stock_only: "1" }

        take = StockTake.last
        expect(take.with_stock_only).to be(true)
        expect(take.stock_take_items.map(&:ingredient)).to contain_exactly(stocked, negative)
      end

      it "keeps zero balances when the box is unticked" do
        post admin_inventory_stock_takes_path, params: { location_id: kitchen.id }

        expect(StockTake.last.stock_take_items.map(&:ingredient)).to contain_exactly(stocked, empty, negative)
      end
    end

    describe "chosen items" do
      let!(:picked) { create(:ingredient, company: company, ingredient_category: category, name: "Picked") }
      let!(:picked_zero) { create(:ingredient, company: company, ingredient_category: category, name: "Picked zero") }
      let!(:not_picked) { create(:ingredient, company: company, ingredient_category: category, name: "Not picked") }
      let!(:elsewhere) { create(:ingredient, company: company, ingredient_category: category, name: "Elsewhere") }

      before do
        create(:ingredient_location, location: kitchen, ingredient: picked, quantity_on_hand: 3.0)
        create(:ingredient_location, location: kitchen, ingredient: picked_zero, quantity_on_hand: 0)
        create(:ingredient_location, location: kitchen, ingredient: not_picked, quantity_on_hand: 9.0)
        create(:ingredient_location, location: branch, ingredient: elsewhere, quantity_on_hand: 1.0)
      end

      it "seeds only the chosen ingredients, zero balances included, and ignores the stock box" do
        post admin_inventory_stock_takes_path, params: {
          location_id: kitchen.id, item_scope: "picked", with_stock_only: "1",
          ingredient_ids: [picked.id, picked_zero.id]
        }

        take = StockTake.last
        expect(take.items_hand_picked).to be(true)
        expect(take.with_stock_only).to be(false)
        expect(take.stock_take_items.map(&:ingredient)).to contain_exactly(picked, picked_zero)
      end

      it "drops a chosen ingredient that is not stocked at the location" do
        post admin_inventory_stock_takes_path, params: {
          location_id: kitchen.id, item_scope: "picked", ingredient_ids: [picked.id, elsewhere.id]
        }

        expect(StockTake.last.stock_take_items.map(&:ingredient)).to eq([picked])
      end

      it "narrows chosen items to the vendor when one is set" do
        supplier = Supplier.create!(company: company, name: "Metro Foods")
        SupplierIngredient.create!(supplier: supplier, ingredient: picked, price_cents: 100, preferred: true)
        SupplierIngredient.create!(supplier: supplier, ingredient: picked_zero, price_cents: 100)

        post admin_inventory_stock_takes_path, params: {
          location_id: kitchen.id, supplier_id: supplier.id, item_scope: "picked",
          ingredient_ids: [picked.id, picked_zero.id]
        }

        expect(StockTake.last.stock_take_items.map(&:ingredient)).to eq([picked])
      end

      it "refuses to start with nothing chosen" do
        expect {
          post admin_inventory_stock_takes_path, params: { location_id: kitchen.id, item_scope: "picked" }
        }.not_to change(StockTake, :count)
        expect(flash[:alert]).to eq(I18n.t("inventory.stock_takes.index.pick_items_required"))
      end

      it "offers the picker only ingredients stocked at an offered location" do
        get new_admin_inventory_stock_take_path

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Picked", "Elsewhere")
      end
    end

    it "blocks a second in-progress count for the same location" do
      create(:ingredient_location, location: kitchen, ingredient: ingredient, quantity_on_hand: 1.0)
      StockTake.create!(company: company, user: owner, location: kitchen, status: "in_progress", started_at: Time.current)

      expect {
        post admin_inventory_stock_takes_path, params: { location_id: kitchen.id }
      }.not_to change(StockTake, :count)
      expect(flash[:alert]).to be_present
    end

    it "blocks a new count while the location has a completing take" do
      create(:ingredient_location, location: kitchen, ingredient: ingredient, quantity_on_hand: 1.0)
      StockTake.create!(company: company, user: owner, location: kitchen, status: "completing", started_at: Time.current)

      expect {
        post admin_inventory_stock_takes_path, params: { location_id: kitchen.id }
      }.not_to change(StockTake, :count)
      expect(flash[:alert]).to be_present
    end
  end

  describe "quantities in packs" do
    let(:pickles) do
      create(:ingredient, company: company, ingredient_category: category, unit: "ml", reorder_threshold: 1).tap do |ing|
        ing.ingredient_units.create!(unit: "liters", base_units_per_unit: 5500, company: company)
      end
    end

    def cell(name)
      Nokogiri::HTML(response.body).at("[data-testid=#{name}-cell]").text.squish
    end

    def label(unit) = I18n.t("inventory.unit_labels.#{unit}", locale: :ar)

    %w[in_progress completed].each do |status|
      it "shows expected and variance as packs plus the rest on a take #{status}" do
        take = StockTake.create!(company: company, user: owner, location: kitchen, status: status, started_at: Time.current)
        item = take.stock_take_items.new(ingredient: pickles, expected_quantity: 16_620, counted_quantity: 2, counted_unit: "liters")
        item.calculate_variance!
        item.save!

        get admin_inventory_stock_take_path(take)

        expect(cell("expected")).to eq("3#{label("liters")}120#{label("ml")}16,620#{label("ml")}")
        expect(cell("variance")).to eq("-1#{label("liters")}-120#{label("ml")}")
        # Typed in whole packs already: only the main-unit total is added.
        expect(cell("counted")).to eq("2#{label("liters")}11,000#{label("ml")}")
      end
    end

    describe "with a count unit smaller than the biggest one" do
      let(:spoons) do
        create(:ingredient, company: company, ingredient_category: category, unit: "pieces", reorder_threshold: 1).tap do |ing|
          ing.ingredient_units.create!(unit: "packs", base_units_per_unit: 50, company: company)
          ing.ingredient_units.create!(unit: "bales", base_units_per_unit: 3000, company: company)
          ing.update!(count_unit: "packs")
        end
      end
      let(:take) { StockTake.create!(company: company, user: owner, location: kitchen, status: "in_progress", started_at: Time.current) }
      let!(:item) { take.stock_take_items.create!(ingredient: spoons, expected_quantity: 11_351) }
      let(:biggest_first) { "3#{label("bales")}47#{label("packs")}1#{label("pieces")}11,351#{label("pieces")}" }

      def shown_unit
        # The count form's own field; a label beside it, never a dropdown.
        page = Nokogiri::HTML(response.body)
        field = page.at("[name='stock_take_items[#{item.id}][counted_unit]']")
        expect([field.name, field["type"]]).to eq(%w[input hidden])
        expect(page.at("[data-testid=count-unit]").text).to eq(label(field["value"]))
        field["value"]
      end

      it "counts in the count unit, with expected from the biggest unit before and after saving" do
        get admin_inventory_stock_take_path(take)
        expect(shown_unit).to eq("packs")
        expect(cell("expected")).to eq(biggest_first)
        expect(response.body).not_to include('data-testid="counted-cell"')

        patch admin_inventory_stock_take_path(take), params: {
          stock_take_items: { item.id => { counted_quantity: "121", counted_unit: "packs" } }
        }
        get admin_inventory_stock_take_path(take)

        expect(shown_unit).to eq("packs")
        expect(cell("expected")).to eq(biggest_first)
        expect(cell("counted")).to eq("2#{label("bales")}1#{label("packs")}6,050#{label("pieces")}")
        expect(cell("variance")).to eq("-1#{label("bales")}-46#{label("packs")}-1#{label("pieces")}")
      end

      it "counts in the main unit when no count unit is set" do
        spoons.update!(count_unit: nil)

        get admin_inventory_stock_take_path(take)

        expect(shown_unit).to eq("pieces")
        expect(cell("expected")).to eq(biggest_first)
      end

      it "keeps an uncounted line on the count unit even after a save stored another" do
        item.update!(counted_unit: "bales")

        get admin_inventory_stock_take_path(take)

        expect(shown_unit).to eq("packs")
      end

      it "reads from the biggest unit on a closed take, counted or not" do
        take.update!(status: "completed")

        get admin_inventory_stock_take_path(take)

        expect(cell("expected")).to eq(biggest_first)
      end
    end

    it "restates a completed count typed in the main unit" do
      take = StockTake.create!(company: company, user: owner, location: kitchen, status: "completed", started_at: Time.current)
      item = take.stock_take_items.new(ingredient: pickles, expected_quantity: 16_500, counted_quantity: 11_200, counted_unit: "ml")
      item.calculate_variance!
      item.save!

      get admin_inventory_stock_take_path(take)

      expect(cell("expected")).to eq("3#{label("liters")}16,500#{label("ml")}")
      # 11,200 was typed and is the total, so it needs no "typed" note.
      expect(cell("counted")).to eq("2#{label("liters")}200#{label("ml")}11,200#{label("ml")}")
    end

    it "shows a completed count under one pack as the main-unit total, once" do
      take = StockTake.create!(company: company, user: owner, location: kitchen, status: "completed", started_at: Time.current)
      item = take.stock_take_items.new(ingredient: pickles, expected_quantity: 16_500, counted_quantity: 0.5, counted_unit: "liters")
      item.calculate_variance!
      item.save!

      get admin_inventory_stock_take_path(take)

      expect(cell("counted")).to eq("0.5#{label("liters")}2,750#{label("ml")}")
    end

    %w[in_progress completed].each do |status|
      it "names the category under the item, unless grouped by it, on a take #{status}" do
        take = StockTake.create!(company: company, user: owner, location: kitchen, status: status, started_at: Time.current)
        take.stock_take_items.create!(ingredient: pickles, expected_quantity: 5500)

        get admin_inventory_stock_take_path(take)
        page = Nokogiri::HTML(response.body)
        expect(page.at("[data-testid=item-category]").text).to eq(category.name)
        expect(page.css("thead a[href*='sort=category']").size).to eq(1)
        # Money columns: only the variance value (user's choice 2026-12-16).
        expect(page.css("thead a").map { |a| a["href"][/sort=(\w+_value)/, 1] }.compact).to eq(%w[variance_value])
        expect(page.css("thead th").size).to eq(page.at("[data-testid=expected-cell]").parent.css("> td").size)

        get admin_inventory_stock_take_path(take, group_by: "category")
        page = Nokogiri::HTML(response.body)
        expect(page.css("[data-testid=item-category]")).to be_empty
        expect(page.at("td[colspan]")["colspan"].to_i).to eq(page.css("thead th").size)
      end
    end

    it "notes what was typed when it was a fraction of a pack" do
      take = StockTake.create!(company: company, user: owner, location: kitchen, status: "completed", started_at: Time.current)
      item = take.stock_take_items.new(ingredient: pickles, expected_quantity: 16_500, counted_quantity: 1.2, counted_unit: "liters")
      item.calculate_variance!
      item.save!

      get admin_inventory_stock_take_path(take)

      typed = I18n.t("inventory.stock_takes.show.typed_count", count: "1.2 #{label("liters")}", locale: :ar)
      expect(cell("counted")).to eq("1#{label("liters")}1,100#{label("ml")}6,600#{label("ml")}#{typed}")
    end

    it "adds no total to an ingredient counted only in its main unit" do
      take = StockTake.create!(company: company, user: owner, location: kitchen, status: "completed", started_at: Time.current)
      item = take.stock_take_items.new(ingredient: ingredient, expected_quantity: 4, counted_quantity: 3, counted_unit: ingredient.unit)
      item.calculate_variance!
      item.save!

      get admin_inventory_stock_take_path(take)

      expect(Nokogiri::HTML(response.body).css("[data-testid=base-total]")).to be_empty
    end
  end

  describe "PATCH update" do
    it "saves a count entered in an alternate unit and converts variance to the base unit" do
      oil = create(:ingredient, company: company, ingredient_category: category, unit: "ml",
        quantity_on_hand: 0, cost_per_unit_cents: 2, reorder_threshold: 1)
      oil.ingredient_units.create!(unit: "liters", base_units_per_unit: 1000, company: company)
      create(:ingredient_location, location: kitchen, ingredient: oil, quantity_on_hand: 1000.0)

      take = StockTake.create!(company: company, user: owner, location: kitchen, status: "in_progress", started_at: Time.current)
      item = take.stock_take_items.create!(ingredient: oil, expected_quantity: 1000)

      patch admin_inventory_stock_take_path(take), params: {
        stock_take_items: {
          item.id => { counted_quantity: "1.2", counted_unit: "liters" }
        }
      }

      item.reload
      expect(item.counted_quantity.to_d).to eq(1.2)
      expect(item.counted_unit).to eq("liters")
      expect(item.variance.to_d).to eq(200)
    end

    it "saves a reason and note per line, ignoring an unknown reason" do
      create(:ingredient_location, location: kitchen, ingredient: ingredient, quantity_on_hand: 4)
      take = StockTake.create!(company: company, user: owner, location: kitchen, status: "in_progress", started_at: Time.current)
      item = take.stock_take_items.create!(ingredient: ingredient, expected_quantity: 4)

      patch admin_inventory_stock_take_path(take), params: {
        stock_take_items: { item.id => { counted_quantity: "3", counted_unit: ingredient.unit, reason: "damaged_expired", note: " box torn " } }
      }
      expect(item.reload.slice(:reason, :note)).to eq("reason" => "damaged_expired", "note" => "box torn")

      patch admin_inventory_stock_take_path(take), params: {
        stock_take_items: { item.id => { counted_quantity: "3", counted_unit: ingredient.unit, reason: "aliens" } }
      }
      expect(item.reload.reason).to eq("damaged_expired")

      get admin_inventory_stock_take_path(take)
      expect(Nokogiri::HTML(response.body).at("[data-testid=reason-select] option[selected]")["value"]).to eq("damaged_expired")
    end
  end

  describe "POST complete" do
    def build_take_with_variance(reason: "unknown")
      create(:ingredient_location, location: kitchen, ingredient: ingredient, quantity_on_hand: 0.0)
      take = StockTake.create!(company: company, user: owner, location: kitchen, status: "in_progress", started_at: Time.current)
      item = take.stock_take_items.create!(ingredient: ingredient, expected_quantity: 0)
      item.update!(counted_quantity: 9, reason: reason)
      item.calculate_variance!
      item.save!
      take
    end

    it "enqueues completion and does not apply stock until the job runs" do
      take = build_take_with_variance

      expect {
        post complete_admin_inventory_stock_take_path(take)
      }.to have_enqueued_job(Inventory::CompleteStockTakeJob).with(take.id, owner.id)

      take.reload
      expect(take.status).to eq("completing")
      expect(kitchen.ingredient_stock(ingredient).quantity_on_hand.to_d).to eq(0)
      expect(flash[:notice]).to eq(I18n.t("flash.stock_take.completing"))
    end

    # Confirm used to resend the counts the page was opened with, undoing what
    # the sheet had autosaved since: 2 of the big unit became 2 of the small one.
    it "applies the saved counts, never counts sent along with Confirm" do
      take = build_take_with_variance
      item = take.stock_take_items.sole
      ingredient.ingredient_units.create!(unit: "liters", base_units_per_unit: 1000, company: company)
      item.update!(counted_quantity: 2, counted_unit: "liters")
      item.calculate_variance!
      item.save!

      post complete_admin_inventory_stock_take_path(take), params: {
        stock_take_items: { item.id => { counted_quantity: "5", counted_unit: ingredient.unit } }
      }

      expect(take.reload.status).to eq("completing")
      expect(item.reload).to have_attributes(counted_quantity: 2, counted_unit: "liters", variance: 2000)
    end

    it "sends no counts from the Confirm form" do
      take = build_take_with_variance

      get admin_inventory_stock_take_path(take)

      form = Nokogiri::HTML(response.body).at("form[action='#{complete_admin_inventory_stock_take_path(take)}']")
      expect(form.css("[name^=stock_take_items]")).to be_empty
      expect(form["data-action"]).to eq("submit->stock-take-group#confirmComplete")
    end

    it "makes every sort header wait for the pending save" do
      take = build_take_with_variance

      get admin_inventory_stock_take_path(take)

      links = Nokogiri::HTML(response.body).css("form[data-stock-take-group-target=form] thead a")
      expect(links.size).to eq(7)
      expect(links.map { |link| link["data-action"] }.uniq).to eq([ "click->stock-take-group#switchGroup" ])
    end

    it "refuses to complete while a differing line has no reason" do
      take = build_take_with_variance(reason: nil)

      expect {
        post complete_admin_inventory_stock_take_path(take)
      }.not_to have_enqueued_job(Inventory::CompleteStockTakeJob)

      expect(response).to redirect_to(admin_inventory_stock_take_path(take))
      expect(flash[:alert]).to include(ingredient.name)
      expect(take.reload.status).to eq("in_progress")

      get admin_inventory_stock_take_path(take)
      expect(Nokogiri::HTML(response.body).at("[data-testid=reasons-missing]")).to be_present
    end

    it "lets a failed take be retried as it stands" do
      take = build_take_with_variance(reason: nil)
      take.update!(status: "failed")
      expect {
        post complete_admin_inventory_stock_take_path(take)
      }.to have_enqueued_job(Inventory::CompleteStockTakeJob)
    end

    it "applies the variance when the job runs" do
      take = build_take_with_variance

      perform_enqueued_jobs only: Inventory::CompleteStockTakeJob do
        post complete_admin_inventory_stock_take_path(take)
      end

      take.reload
      expect(take.status).to eq("completed")
      expect(take.completed_at).to be_present

      adjustment = ingredient.stock_adjustments.where(adjustment_type: "cycle_count_correction").last
      expect(adjustment.location).to eq(kitchen)
      expect(kitchen.ingredient_stock(ingredient).quantity_on_hand.to_d).to eq(9)
      expect(ingredient.stock_batches.where(location: kitchen).sum(:quantity_remaining)).to eq(9)
      expect(adjustment.reason_notes).to eq("Stock take ##{take.id} · #{I18n.t('inventory.stock_takes.reasons.unknown')}")

      get admin_inventory_stock_take_path(take)
      expect(Nokogiri::HTML(response.body).at("[data-testid=reason-cell]").text).to include(I18n.t("inventory.stock_takes.reasons.unknown", locale: :ar))
    end
  end

  describe "large counts (usually a unit slip)" do
    before { ingredient.ingredient_units.create!(unit: "kg", base_units_per_unit: 1000, company: company) unless ingredient.unit == "kg" }

    def in_progress_take(counted:, unit:, expected: 42)
      create(:ingredient_location, location: kitchen, ingredient: ingredient, quantity_on_hand: expected)
      take = StockTake.create!(company: company, user: owner, location: kitchen, status: "in_progress", started_at: Time.current)
      item = take.stock_take_items.create!(ingredient: ingredient, expected_quantity: expected)
      item.update!(counted_quantity: counted, counted_unit: unit, reason: "unknown")
      item.calculate_variance!
      item.save!
      take
    end

    it "flags a count far above the balance and refuses to complete until confirmed" do
      take = in_progress_take(counted: 2500, unit: "kg")

      get admin_inventory_stock_take_path(take)
      box = Nokogiri::HTML(response.body).at("[data-testid=large-counts]")
      expect(box.text).to include(ingredient.name)

      expect { post complete_admin_inventory_stock_take_path(take) }.not_to have_enqueued_job(Inventory::CompleteStockTakeJob)
      expect(response).to redirect_to(admin_inventory_stock_take_path(take))
      expect(flash[:alert]).to include(ingredient.name)
      expect(take.reload.status).to eq("in_progress")

      expect {
        post complete_admin_inventory_stock_take_path(take), params: { confirm_large_counts: "1" }
      }.to have_enqueued_job(Inventory::CompleteStockTakeJob)
    end

    it "does not ask about an ordinary count" do
      take = in_progress_take(counted: 40, unit: ingredient.unit)

      get admin_inventory_stock_take_path(take)
      expect(Nokogiri::HTML(response.body).at("[data-testid=large-counts]")).to be_nil
      expect { post complete_admin_inventory_stock_take_path(take) }.to have_enqueued_job(Inventory::CompleteStockTakeJob)
    end

    it "holds a large Count now until the box is ticked, keeping what was typed" do
      create(:ingredient_location, location: branch, ingredient: ingredient, quantity_on_hand: 42)
      back = "/admin/accounting/ingredient_usage_reports?ingredient_id=x"
      params = { location_id: branch.id, ingredient_id: ingredient.id, counted_quantity: "2500",
                 counted_unit: "kg", reason: "miscount", return_to: back }

      expect { post quick_count_admin_inventory_stock_takes_path, params: params }.not_to change(StockTake, :count)
      expect(response).to redirect_to(back)
      expect(flash[:quick_count]).to include("counted_quantity" => "2500", "reason" => "miscount", "large" => true)
      expect(IngredientLocation.find_by(location: branch, ingredient: ingredient).quantity_on_hand.to_d).to eq(42)

      expect {
        post quick_count_admin_inventory_stock_takes_path, params: params.merge(confirm_large_count: "1")
      }.to change(StockTake, :count).by(1)
      expect(IngredientLocation.find_by(location: branch, ingredient: ingredient).quantity_on_hand.to_d).to eq(ingredient.reload.to_base(2500, "kg"))
    end
  end

  describe "GET show total row" do
    %w[in_progress completed].each do |status|
      it "totals the variance value under its column on a take #{status}" do
        other = create(:ingredient, company: company, ingredient_category: category, name: "Zeta")
        take = StockTake.create!(company: company, user: owner, location: kitchen, status: status, started_at: Time.current)
        [[ingredient, 4], [other, 30]].each do |ing, counted|
          ing.update!(cost_per_unit_cents: 500)
          item = take.stock_take_items.new(ingredient: ing, expected_quantity: 10, counted_quantity: counted)
          item.calculate_variance!
          item.save!
        end

        get admin_inventory_stock_take_path(take)

        page = Nokogiri::HTML(response.body)
        cells = page.css("[data-testid=total-row] td")
        expect(cells[0].text.squish).to end_with("(2)")
        expect(cells[1].text.strip).to eq("70.00") # (-6 + 20) * 5.00
        # The total sits under the variance value header.
        before = page.css("thead th").index { |th| th.at("a[href*='sort=variance_value']") }
        expect(cells[0]["colspan"].to_i).to eq(before)
        expect(before + 2).to eq(page.css("thead th").size)
      end
    end
  end

  describe "GET show footer actions" do
    it "puts save, confirm and cancel in one bar, each tied to its own form" do
      take = StockTake.create!(company: company, user: owner, location: kitchen, status: "in_progress", started_at: Time.current)
      take.stock_take_items.create!(ingredient: ingredient, expected_quantity: 10, counted_quantity: 5000)

      get admin_inventory_stock_take_path(take)

      page = Nokogiri::HTML(response.body)
      bar = page.at("[data-testid=footer-actions]")
      expect(bar.ancestors("form")).to be_empty
      expect(bar.at("input[type=submit][form='stock-take-counts']")).to be_present
      expect(page.at("form#stock-take-counts input[name*='counted_quantity']")).to be_present
      expect(bar.at("form#stock-take-complete")["action"]).to eq(complete_admin_inventory_stock_take_path(take))
      expect(bar.at("form.ms-auto")["action"]).to eq(cancel_admin_inventory_stock_take_path(take))
      expect(bar.at("[data-testid=confirm-large-counts]")["form"]).to eq("stock-take-complete")
    end

    it "shows no action bar once the take is completed" do
      take = StockTake.create!(company: company, user: owner, location: kitchen, status: "completed", started_at: Time.current)

      get admin_inventory_stock_take_path(take)

      expect(Nokogiri::HTML(response.body).at("[data-testid=footer-actions]")).to be_nil
    end
  end

  # The page copies these parts from the answer to an autosave, matched by id.
  describe "saving counts in place" do
    it "answers a save with the refreshed figures under the same ids" do
      take = StockTake.create!(company: company, user: owner, location: kitchen, status: "in_progress", started_at: Time.current)
      item = take.stock_take_items.create!(ingredient: ingredient, expected_quantity: 10)
      live = -> { Nokogiri::HTML(response.body).css("[data-live]").to_h { |el| [el["id"], el] } }

      get admin_inventory_stock_take_path(take)
      before = live.call
      expect(before.keys).to all(be_present)
      expect(before["saved_count_#{item.id}"].text.strip).to be_empty

      patch admin_inventory_stock_take_path(take), params: {
        stock_take_items: { item.id => { counted_quantity: "4", counted_unit: item.entry_unit, reason: "", note: "" } }
      }
      follow_redirect!

      after = live.call
      expect(after.keys).to eq(before.keys)
      expect(Nokogiri::HTML(response.body).at("#stock-take-counts")).to be_present
      expect(after["saved_count_#{item.id}"].text).to include("4")
      expect(after["variance_#{item.id}"].text).to include("-6")
      expect(after["reason_#{item.id}"]["class"]).to include("border-red-400")
      expect(after["stock_take_warnings"].at("[data-testid=reasons-missing]")).to be_present
    end
  end

  describe "GET show sorting" do
    it "sorts by difference, blank differences last" do
      create(:ingredient_location, location: kitchen, ingredient: ingredient, quantity_on_hand: 10)
      other = create(:ingredient, company: company, ingredient_category: category, name: "Zeta")
      blank = create(:ingredient, company: company, ingredient_category: category, name: "Blank")
      take = StockTake.create!(company: company, user: owner, location: kitchen, status: "in_progress", started_at: Time.current)
      [[ingredient, 10, 4], [other, 10, 30], [blank, 10, nil]].each do |ing, expected, counted|
        item = take.stock_take_items.create!(ingredient: ing, expected_quantity: expected, counted_quantity: counted)
        item.calculate_variance!
        item.save!
      end

      %w[variance variance_value unit].each do |key|
        get admin_inventory_stock_take_path(take, sort: key, dir: "desc")
        expect(response).to have_http_status(:ok)
      end

      get admin_inventory_stock_take_path(take, sort: "variance", dir: "desc")
      names = Nokogiri::HTML(response.body).css("tbody tr td:nth-child(2) > span:first-child").map { |name| name.text.strip }
      expect(names.first(3)).to eq(["Zeta", ingredient.name, "Blank"])
    end
  end
end
