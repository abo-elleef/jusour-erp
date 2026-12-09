# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Accounting ingredient consumption report", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let(:rice) { create(:ingredient, company: company, name: "Rice", cost_per_unit_cents: 200) }
  let(:box) { create(:menu_item, company: company, name: "Rice box", base_price_cents: 1000) }
  let(:size) { ModifierGroup.create!(company: company, name: "Size") }
  let(:large) { size.modifiers.create!(company: company, name: "Large") }
  let(:range) { { start_date: "2026-11-21", end_date: "2026-11-21" } }

  before do
    Current.company = company
    sign_in owner
    Recipe.create!(menu_item: box, ingredient: rice, quantity_used: 0.25, unit: "kg")
    ModifierRecipe.create!(company: company, modifier: large, ingredient: rice, quantity: 0.1)
    at = Time.zone.local(2026, 11, 21, 13, 10)
    order = create(:order, user: owner, company: company, status: "completed",
                           subtotal_cents: 3000, total_cents: 3000, created_at: at, placed_at: at)
    create(:order_item, order: order, menu_item: box, quantity: 2, unit_price_cents: 1000)
    create(:order_item, order: order, menu_item: box, quantity: 1, unit_price_cents: 1000)
      .order_item_modifiers.create!(modifier: large, name: "Large", price_adjustment_cents: 0)
  end

  def doc = Nokogiri::HTML(response.body)

  it "asks for an ingredient first" do
    get admin_accounting_ingredient_usage_reports_path(range)
    expect(response).to have_http_status(:ok)
    expect(doc.at("[data-testid=pick-ingredient]")).to be_present
  end

  it "shows what sales used, by item and choice, day and hour" do
    get admin_accounting_ingredient_usage_reports_path(range.merge(ingredient_id: rice.id))
    expect(response).to have_http_status(:ok)
    expect(doc.at("[data-testid=theoretical]").text.squish).to start_with("0.85") # 3 × 0.25 + 0.1
    expect(doc.at("[data-testid=usage-source]").text.squish).to include("Rice box", "0.85")
    choices = doc.css("[data-testid=usage-choice]").map { |tr| tr.css("td").map { |td| td.text.squish }.first(4) }
    expect(choices).to contain_exactly(["Large", "1", "0.35", "0.35"], [I18n.t("accounting.ingredient_usage_reports.no_choice", locale: :ar), "2", "0.25", "0.5"])
    expect(doc.css("[data-testid=usage-by-day] tr").size).to eq(1)
    saturday = doc.css("[data-testid=usage-grid-row]").first.css("td").map { |td| td.text.squish }
    expect(saturday).to eq(%w[0.85 0.85])
  end

  it "reconciles stock: opening + received - used by sales = expected, against the system balance" do
    branch = create(:location, :branch, company: company)
    at = Time.zone.local(2026, 11, 21, 9)
    StockAdjustment.create!(ingredient: rice, user: owner, location: branch, quantity_delta: 5, adjustment_type: "vendor_invoice",
                            reason_notes: "test", created_at: at, updated_at: at)

    get admin_accounting_ingredient_usage_reports_path(range.merge(ingredient_id: rice.id, location_id: branch.id))
    expect(doc.at("[data-testid=rec-received]").text.squish).to eq("5")
    expect(doc.at("[data-testid=rec-expected]").text.squish).to start_with("5") # this branch sold nothing
    expect(doc.at("[data-testid=rec-book]").text.squish).to eq("5")
    expect(doc.at("[data-testid=rec-difference]").text.squish).to eq("0")
    expect(doc.at("[data-testid=item-card-link]")["href"]).to eq(admin_inventory_reports_item_card_path(
      ingredient_id: rice.id, location_id: branch.id, start_date: Date.new(2026, 11, 21), end_date: Date.new(2026, 11, 21)
    ))

    get admin_accounting_ingredient_usage_reports_path(range.merge(ingredient_id: rice.id))
    expect(doc.at("[data-testid=rec-sales]").text.squish).to eq("0.85")
    expect(doc.at("[data-testid=rec-expected]").text.squish).to start_with("4.15")
    expect(doc.at("[data-testid=rec-difference]").text.squish).to eq("+0.85")
  end

  describe "Count now box" do
    let(:branch) { create(:location, :branch, company: company, name: "Downtown") }

    it "shows the balance right now and posts a one-item count" do
      create(:ingredient_location, ingredient: rice, location: branch, quantity_on_hand: 7)
      get admin_accounting_ingredient_usage_reports_path(range.merge(ingredient_id: rice.id, location_id: branch.id))
      box = doc.at("[data-testid=quick-count]")
      expect(box).to be_present
      expect(box.at("[data-testid=quick-count-on-hand]").text.squish).to start_with("7")
      expect(box.at("form")["action"]).to eq(quick_count_admin_inventory_stock_takes_path)
      expect(box.at("input[name=location_id]")["value"]).to eq(branch.id)
      expect(box.css("[data-testid=quick-count-reason] option").map { |o| o["value"] }).to eq([""] + StockTakeItem::REASONS)
    end

    it "shows the last count's reason and note" do
      take = StockTake.create!(company: company, user: owner, location: branch, status: "completed", completed_at: Time.current)
      take.stock_take_items.create!(ingredient: rice, expected_quantity: 5, counted_quantity: 4, variance: -1,
                                    reason: "damaged_expired", note: "wet bag")
      get admin_accounting_ingredient_usage_reports_path(range.merge(ingredient_id: rice.id, location_id: branch.id))
      expect(doc.at("[data-testid=quick-count-last]").text.squish).to include(I18n.t("inventory.stock_takes.reasons.damaged_expired", locale: :ar), "wet bag")
    end

    it "is not shown for all branches together" do
      get admin_accounting_ingredient_usage_reports_path(range.merge(ingredient_id: rice.id))
      expect(doc.at("[data-testid=quick-count]")).to be_nil
    end

    it "is not shown to a user who cannot take stock" do
      viewer = create(:user, company: company, wages_account_code: 2502)
      allow_any_instance_of(User).to receive(:can?).and_call_original
      allow_any_instance_of(User).to receive(:can?).with("inventory:manage").and_return(false)
      sign_in viewer
      get admin_accounting_ingredient_usage_reports_path(range.merge(ingredient_id: rice.id, location_id: branch.id))
      expect(doc.at("[data-testid=quick-count]")).to be_nil
    end
  end

  it "hides actual, variance and the reconciliation for an hour window" do
    get admin_accounting_ingredient_usage_reports_path(range.merge(ingredient_id: rice.id, from_hour: 22, to_hour: 2))
    expect(doc.at("[data-testid=reconciliation]")).to be_nil
    expect(doc.at("[data-testid=actual]")).to be_nil
    expect(doc.at("[data-testid=theoretical]").text.squish).to start_with("0")
  end

  it "is linked from each ingredient row of Sales & consumption" do
    get admin_accounting_usage_reports_path(range.merge(tab: "consumption"))
    expect(response.body).to include(admin_accounting_ingredient_usage_reports_path(ingredient_id: rice.id, start_date: Date.new(2026, 11, 21), end_date: Date.new(2026, 11, 21)).gsub("&", "&amp;"))
  end
end
