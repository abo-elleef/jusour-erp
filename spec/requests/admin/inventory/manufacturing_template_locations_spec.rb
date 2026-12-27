# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "Manufacturing templates per location", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveSupport::Testing::TimeHelpers

  # Midday: just after midnight the business day is still the day before.
  around { |example| travel_to(Time.zone.local(2026, 12, 15, 14)) { example.run } }

  let(:company) { create(:company) }
  let!(:owner) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:raw) { create(:ingredient, company: company, ingredient_category: category, name: "Raw", quantity_on_hand: 0) }
  let(:cooked) { create(:ingredient, company: company, ingredient_category: category, name: "Cooked", quantity_on_hand: 0) }
  let!(:branch) { create(:location, company: company, name: "Restaurant") }
  let!(:kitchen) { create(:location, :central_kitchen, company: company, name: "Lab") }
  let!(:template) do
    record = ManufacturingTemplate.new(company: company, name: "Rice", output_ingredient: cooked, yield_quantity: 2, active: true)
    record.manufacturing_template_lines.build(ingredient: raw, quantity_used: 1)
    record.tap(&:save!)
  end

  before do
    Current.company = company
    sign_in owner
  end

  def set_modes(modes)
    rows = modes.each_with_index.to_h { |(location, mode), i| [i.to_s, { location_id: location.id, mode: mode }] }
    patch admin_inventory_manufacturing_template_path(template, tab: "locations"),
      params: { manufacturing_template: { manufacturing_template_locations_attributes: rows } }
    template.reload
  end

  def record_by_hand(location)
    post admin_inventory_manufacturing_runs_path, params: { bulk: {
      location_id: location.id, occurred_on: Date.current.to_s,
      rows: { template.id => { template_id: template.id, runs_count: "1", shelf_life_days: "1" } }
    } }
  end

  it "shows every location in its own tab, automatic at branches only" do
    get admin_inventory_manufacturing_template_path(template, tab: "locations"),
      headers: { "Turbo-Frame" => Admin::Inventory::ManufacturingTemplatesController::TAB_FRAME }

    page = Nokogiri::HTML(response.body)
    options = page.css("select[name*='manufacturing_template_locations_attributes']")
      .to_h { |select| [select["aria-label"], select.css("option").map { |option| option["value"] }] }
    expect(options).to eq("Lab" => %w[manual not_made], "Restaurant" => %w[manual automatic not_made])
  end

  it "saves the settings, keeping no row for a location left on manual" do
    set_modes(branch => "automatic", kitchen => "manual")
    expect(template.manufacturing_template_locations.map { |s| [s.location, s.mode] }).to eq([[branch, "automatic"]])
    expect(response).to redirect_to(admin_inventory_manufacturing_template_path(template, tab: "locations"))

    get admin_inventory_manufacturing_template_path(template, tab: "history"),
      headers: { "Turbo-Frame" => Admin::Inventory::ManufacturingTemplatesController::TAB_FRAME }
    expect(response.body).to include("Restaurant", I18n.t("accounting.audit_history.values.mode.automatic"))
  end

  it "refuses another company's location" do
    other = create(:location, company: create(:company))
    set_modes(other => "not_made")
    expect(response).to have_http_status(:unprocessable_entity)
    # Still on the locations tab, with the message and the fields.
    page = Nokogiri::HTML(response.body)
    expect(page.at_css("[role=alert]")).to be_present
    expect(page.css("select[name*='manufacturing_template_locations_attributes']")).to be_present
  end

  it "refuses recording by hand where it is automatic or not made" do
    set_modes(branch => "automatic", kitchen => "not_made")

    expect { record_by_hand(branch) }.not_to change(ManufacturingRun, :count)
    expect(response.body).to include(I18n.t("production.not_by_hand.automatic", template: "Rice", location: "Restaurant"))
    expect { record_by_hand(kitchen) }.not_to change(ManufacturingRun, :count)
    expect(response.body).to include(I18n.t("production.not_by_hand.not_made", template: "Rice", location: "Lab"))
  end

  it "tells the production sheet where a template is left out" do
    set_modes(branch => "automatic")
    get new_admin_inventory_manufacturing_run_path

    row = Nokogiri::HTML(response.body).at_css("tr[data-name='Rice']")
    expect(row["data-not-by-hand-at"]).to eq(branch.id)
  end

  it "records the day's cooking before a stock count reads the balances" do
    set_modes(branch => "automatic")
    { raw => 10, cooked => -4 }.each do |ingredient, quantity|
      StockAdjustment.create!(ingredient: ingredient, user: owner, location: branch, quantity_delta: quantity,
        adjustment_type: quantity.positive? ? "manual_add" : "consumption", maintain_batches: true)
    end

    post admin_inventory_stock_takes_path, params: { location_id: branch.id }

    expected = StockTake.last.stock_take_items.to_h { |item| [item.ingredient.name, item.expected_quantity.to_i] }
    expect(expected).to eq("Raw" => 8, "Cooked" => 0)
  end

  describe "when the day ends" do
    before do
      set_modes(branch => "automatic")
      Current.company = company # the request above cleared it
      StockAdjustment.create!(ingredient: cooked, user: owner, location: branch, quantity_delta: -4, adjustment_type: "consumption")
    end

    it "records it when a manual branch closes its day" do
      branch.update!(business_day_mode: "manual")
      LocationOperatingDay.ensure_open!(branch, date: Date.current, user: owner)

      expect(Accounting::AdvanceBusinessDay.call(location: branch, user: owner)).to be_success
      expect(ManufacturingRun.sole).to have_attributes(automatic: true, occurred_on: Date.new(2026, 12, 15))
    end

    it "records it in the nightly task for automatic branches, before costs are refreshed" do
      Rails.application.load_tasks if Rake::Task.tasks.empty?
      tasks = %w[record_automatic_manufacturing sync_manufactured_costs].map { |name| Rake::Task["inventory:#{name}"] }
      tasks.each(&:reenable)
      travel_back
      travel_to(Time.zone.local(2026, 12, 16, 6, 30))

      expect { tasks.last.invoke }.to output(/Recorded 1 automatic production run/).to_stdout
      expect(ManufacturingRun.sole.occurred_on).to eq(Date.new(2026, 12, 15))
    end
  end
end
