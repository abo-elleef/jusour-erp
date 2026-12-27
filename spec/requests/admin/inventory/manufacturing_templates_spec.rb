# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Inventory::ManufacturingTemplates", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let!(:output) { create(:ingredient, company: company, ingredient_category: category, name: "Sauce Base") }
  let!(:input) { create(:ingredient, company: company, ingredient_category: category, name: "Tomato") }

  let(:tab_frame) { { "Turbo-Frame" => Admin::Inventory::ManufacturingTemplatesController::TAB_FRAME } }

  before do
    Current.company = company
    sign_in owner
  end

  describe "POST production run (location-aware production)" do
    let(:kitchen) { create(:location, :central_kitchen, company: company) }

    def active_template
      t = ManufacturingTemplate.create!(company: company, name: "Sauce", yield_quantity: 2,
        active: false, output_ingredient: output, yield_unit: output.unit)
      t.manufacturing_template_lines.create!(ingredient: input, quantity_used: 1, unit: input.unit)
      t.update!(active: true)
      t
    end

    it "requires a location and records nothing without one" do
      template = active_template
      expect {
        post production_run_path(template),
          params: { runs_count: 1, shelf_life_days: 3 }
      }.not_to change(ManufacturingRun, :count)
      expect(flash[:alert]).to be_present
    end

    it "produces the output batch at the chosen location" do
      template = active_template
      post production_run_path(template),
        params: { location_id: kitchen.id, runs_count: 1, shelf_life_days: 3 }

      run = ManufacturingRun.last
      expect(run.location).to eq(kitchen)
      expect(output.stock_batches.where(location: kitchen).sum(:quantity_remaining).to_d).to eq(2)
      expect(kitchen.ingredient_stock(output).quantity_on_hand.to_d).to eq(2)
    end

    it "records a backdated production date on the run and its batch" do
      template = active_template
      two_days_ago = 2.days.ago.to_date

      post production_run_path(template),
        params: { location_id: kitchen.id, runs_count: 1, shelf_life_days: 3, occurred_on: two_days_ago.to_s }

      run = ManufacturingRun.last
      expect(run.occurred_on).to eq(two_days_ago)
      batch = output.stock_batches.where(location: kitchen).last
      expect(batch.received_on).to eq(two_days_ago)
      expect(batch.expires_on).to eq(two_days_ago + 3.days)
    end

    it "clamps a future production date to today" do
      template = active_template
      post production_run_path(template),
        params: { location_id: kitchen.id, runs_count: 1, shelf_life_days: 3, occurred_on: 5.days.from_now.to_date.to_s }

      expect(ManufacturingRun.last.occurred_on).to eq(Date.current)
    end
  end

  describe "POST production run (main-ingredient-controlled)" do
    let(:kitchen) { create(:location, :central_kitchen, company: company) }

    def main_template
      t = ManufacturingTemplate.create!(company: company, name: "Meatballs", yield_quantity: 2,
        active: false, output_ingredient: output, yield_unit: output.unit)
      t.manufacturing_template_lines.create!(ingredient: input, quantity_used: 1, unit: input.unit)
      t.update!(active: true, control_mode: "main_ingredient", main_ingredient_id: input.id)
      t
    end

    it "derives the batch count from the main-ingredient amount and produces scaled output" do
      template = main_template

      expect {
        post production_run_path(template),
          params: { location_id: kitchen.id, main_input_quantity: 3, main_input_unit: input.unit, shelf_life_days: 3 }
      }.to change(ManufacturingRun, :count).by(1)

      run = ManufacturingRun.last
      expect(run.runs_count.to_d).to eq(3)                # 3 units of the main input ÷ 1 per batch
      expect(run.main_input_quantity.to_d).to eq(3)
      expect(output.stock_batches.where(location: kitchen).sum(:quantity_remaining).to_d).to eq(6) # 2 × 3
    end

    it "records nothing when the main-ingredient amount is missing or zero" do
      template = main_template

      expect {
        post production_run_path(template),
          params: { location_id: kitchen.id, main_input_quantity: 0, shelf_life_days: 3 }
      }.not_to change(ManufacturingRun, :count)
      expect(flash[:alert]).to be_present
    end
  end

  describe "Details tab (production control)" do
    it "links the output and each input to its item page" do
      template = ManufacturingTemplate.create!(company: company, name: "Meatballs", yield_quantity: 2,
        active: false, output_ingredient: output, yield_unit: output.unit)
      template.manufacturing_template_lines.create!(ingredient: input, quantity_used: 1, unit: input.unit)

      get admin_inventory_manufacturing_template_path(template), headers: tab_frame

      links = Nokogiri::HTML(response.body).css("a[data-mfg-item-link][data-turbo-frame='_top']")
        .reject { |a| a["class"].include?("invisible") }
      expect(links.map { |a| a["href"] }).to eq(
        [admin_inventory_ingredient_path(output), admin_inventory_ingredient_path(input)]
      )
    end

    it "renders the control-mode selector and main-ingredient picker" do
      template = ManufacturingTemplate.create!(company: company, name: "Meatballs", yield_quantity: 2,
        active: false, output_ingredient: output, yield_unit: output.unit)
      template.manufacturing_template_lines.create!(ingredient: input, quantity_used: 1, unit: input.unit)

      get admin_inventory_manufacturing_template_path(template), headers: tab_frame

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("manufacturing_template[control_mode]")
      expect(response.body).to include("manufacturing-units#modeChanged")
      expect(response.body).to include(I18n.t("inventory.manufacturing.templates.main_ingredient"))
    end
  end

  describe "Details tab (line costs)" do
    it "prices each input line and totals them, with the cost data the form recalculates from" do
      salt = create(:ingredient, company: company, ingredient_category: category, name: "Salt")
      input.update_columns(cost_per_unit_cents: 300)
      salt.update_columns(cost_per_unit_cents: 50)
      template = ManufacturingTemplate.create!(company: company, name: "Sauce", yield_quantity: 1,
        active: false, output_ingredient: output, yield_unit: output.unit)
      template.manufacturing_template_lines.create!(ingredient: input, quantity_used: 2, unit: input.unit)
      template.manufacturing_template_lines.create!(ingredient: salt, quantity_used: 4, unit: salt.unit)

      get admin_inventory_manufacturing_template_path(template), headers: tab_frame

      expect(response).to have_http_status(:ok)
      body = Nokogiri::HTML(response.body)
      expect(body.css("[data-mfg-line-cost]").map { |el| el.text.strip }).to include("6.00", "2.00")
      expect(body.at_css("[data-manufacturing-units-target='total']").text.strip).to eq("8.00")
      costs = JSON.parse(body.at_css("form[data-manufacturing-units-costs-value]")["data-manufacturing-units-costs-value"])
      expect(costs[input.id.to_s]["cost"]).to eq(300.0)
      expect(costs[input.id.to_s]["factors"][input.unit]).to eq(1.0)
    end

    it "lists the input lines by line cost, most expensive first" do
      template = ManufacturingTemplate.create!(company: company, name: "Sauce", yield_quantity: 1,
        active: false, output_ingredient: output, yield_unit: output.unit)
      # [unit cost, quantity]: the order follows the line's cost, not the unit cost.
      { "Salt" => [50, 4], "Oil" => [100, 9], "Saffron" => [500, 1] }.each do |name, (cost, quantity)|
        item = create(:ingredient, company: company, ingredient_category: category, name: name)
        item.update_columns(cost_per_unit_cents: cost)
        template.manufacturing_template_lines.create!(ingredient: item, quantity_used: quantity, unit: item.unit)
      end

      get admin_inventory_manufacturing_template_path(template), headers: tab_frame

      costs = Nokogiri::HTML(response.body).css("[data-manufacturing-units-target='list'] [data-mfg-line-cost]")
      expect(costs.map { |el| el.text.strip }).to eq(%w[9.00 5.00 2.00])
    end
  end

  describe "GET manufacturing_run show" do
    it "surfaces the main-ingredient amount for a main-driven run" do
      kitchen = create(:location, :central_kitchen, company: company)
      template = ManufacturingTemplate.create!(company: company, name: "Meatballs", yield_quantity: 2,
        active: false, output_ingredient: output, yield_unit: output.unit)
      template.manufacturing_template_lines.create!(ingredient: input, quantity_used: 1, unit: input.unit)
      template.update!(active: true, control_mode: "main_ingredient", main_ingredient_id: input.id)
      run = ManufacturingRun.create!(manufacturing_template: template, user: owner, location: kitchen,
        runs_count: 3, occurred_on: Date.current, shelf_life_days: 3,
        main_input_quantity: 3, main_input_unit: input.unit)

      get admin_inventory_manufacturing_run_path(run)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("inventory.manufacturing.runs.main_input"))
    end

    it "renders the run with a print button and inputs/output" do
      kitchen = create(:location, :central_kitchen, company: company)
      template = ManufacturingTemplate.create!(company: company, name: "Sauce", yield_quantity: 2,
        active: false, output_ingredient: output, yield_unit: output.unit)
      template.manufacturing_template_lines.create!(ingredient: input, quantity_used: 1, unit: input.unit)
      run = ManufacturingRun.create!(manufacturing_template: template, user: owner,
        location: kitchen, runs_count: 1, occurred_on: Date.current, shelf_life_days: 3)

      get admin_inventory_manufacturing_run_path(run)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("window.print()")
      expect(response.body).to include(kitchen.name)
      expect(response.body).to include(input.name)   # input used
      expect(response.body).to include(output.name)  # output produced
    end

    it "undoes a recorded run and restores source stock" do
      kitchen = create(:location, :central_kitchen, company: company)
      input.ingredient_locations.create!(location: kitchen, quantity_on_hand: 5, reorder_threshold: 0)
      StockBatch.create!(
        ingredient: input, location: kitchen,
        quantity_received: 5, quantity_remaining: 5,
        cost_per_unit_cents: 100, received_on: Date.current
      )
      template = ManufacturingTemplate.create!(company: company, name: "Sauce Undo", yield_quantity: 2,
        active: false, output_ingredient: output, yield_unit: output.unit)
      template.manufacturing_template_lines.create!(ingredient: input, quantity_used: 1, unit: input.unit)
      template.update!(active: true)

      post production_run_path(template),
        params: { location_id: kitchen.id, runs_count: 1, shelf_life_days: 3 }
      run = ManufacturingRun.last

      post reverse_admin_inventory_manufacturing_run_path(run)

      expect(response).to redirect_to(admin_inventory_manufacturing_run_path(run))
      expect(run.reload).to be_reversed
      expect(input.reload.quantity_on_hand.to_d).to eq(5)
      expect(output.reload.quantity_on_hand.to_d).to eq(0)

      get admin_inventory_manufacturing_run_path(run)
      expect(response.body).to include(I18n.t("inventory.manufacturing.runs.reversed_badge"))
      expect(response.body).not_to include("reverse_admin_inventory_manufacturing_run")
    end
  end

  def template_for(name, position:)
    ManufacturingTemplate.create!(company: company, name: name, yield_quantity: 1, position: position,
      active: false, output_ingredient: output, yield_unit: output.unit)
  end

  it "renders the index with a sortable list and a position column" do
    template_for("Alpha", position: 0)

    get admin_inventory_manufacturing_templates_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("data-controller=\"sortable-list\"")
    expect(response.body).to include(reorder_admin_inventory_manufacturing_templates_path)
    expect(response.body).to include(I18n.t("inventory.manufacturing.templates.position"))
  end

  it "persists a new order via the reorder endpoint" do
    a = template_for("Alpha", position: 0)
    b = template_for("Beta", position: 1)

    patch reorder_admin_inventory_manufacturing_templates_path,
      params: { positions: { a.id => 1, b.id => 0 } }

    expect(response).to have_http_status(:ok)
    expect(a.reload.position).to eq(1)
    expect(b.reload.position).to eq(0)
    expect(ManufacturingTemplate.ordered.pluck(:name)).to eq(%w[Beta Alpha])
  end

  it "shows print and delete as icons whose names come up on hover" do
    template = template_for("Alpha", position: 0)

    get admin_inventory_manufacturing_template_path(template)

    doc = Nokogiri::HTML(response.body)
    print_link = doc.at_css(%(a[href="#{print_admin_inventory_manufacturing_template_path(template)}"]))
    delete_button = doc.at_css(%(form[action="#{admin_inventory_manufacturing_template_path(template)}"] button))
    { print_link => "print_button", delete_button => "delete" }.each do |control, key|
      label = I18n.t("inventory.manufacturing.templates.#{key}")
      expect(control.at_css("svg")).to be_present
      expect(control.text.strip).to be_empty
      expect(control["data-tip"]).to eq(label)
      expect(control["aria-label"]).to eq(label)
    end
  end

  describe "POST duplicate" do
    let(:template) do
      salt = create(:ingredient, company: company, ingredient_category: category, name: "Salt")
      t = ManufacturingTemplate.create!(company: company, name: "Sauce", yield_quantity: 2.5, position: 3,
        active: false, notes: "Stir well", output_ingredient: output, yield_unit: output.unit)
      t.manufacturing_template_lines.create!(ingredient: input, quantity_used: 1.25, unit: input.unit)
      t.manufacturing_template_lines.create!(ingredient: salt, quantity_used: 4, unit: salt.unit)
      t.reload.update!(active: true, control_mode: "main_ingredient", main_ingredient_id: input.id)
      t
    end

    let(:copy_name) { I18n.t("inventory.manufacturing.templates.copy_name", name: "Sauce") }

    def line_values(record)
      record.manufacturing_template_lines.reload.map { |l| [l.ingredient_id, l.quantity_used, l.unit_id] }
    end

    it "copies the settings and input lines into a new inactive template and opens it" do
      template
      expect { post duplicate_admin_inventory_manufacturing_template_path(template) }
        .to change(ManufacturingTemplate, :count).by(1)

      copy = ManufacturingTemplate.find_by!(name: copy_name)
      expect(response).to redirect_to(admin_inventory_manufacturing_template_path(copy))
      copied = %w[company_id output_ingredient_id yield_quantity yield_unit_id control_mode main_ingredient_id notes position]
      expect(copy.attributes.slice(*copied)).to eq(template.attributes.slice(*copied))
      expect(copy).not_to be_active
      expect(line_values(copy)).to match_array(line_values(template))
      expect(template.reload).to be_active
      expect(template.manufacturing_template_lines.count).to eq(2)
    end

    it "numbers further copies so names stay unique" do
      3.times { post duplicate_admin_inventory_manufacturing_template_path(template) }

      expect(ManufacturingTemplate.pluck(:name)).to contain_exactly(
        "Sauce", copy_name, "#{copy_name} 2", "#{copy_name} 3"
      )
    end

    it "names the input whose unit is gone and creates nothing" do
      crate = Unit.find_or_create_by!(company: company, name: "crate")
      template.manufacturing_template_lines.find_by!(ingredient: input).update_column(:unit_id, crate.id)

      expect { post duplicate_admin_inventory_manufacturing_template_path(template) }
        .not_to change(ManufacturingTemplate, :count)
      expect(flash[:alert]).to include("Tomato")
    end

    it "shows the button on the list and the template page" do
      [admin_inventory_manufacturing_templates_path, admin_inventory_manufacturing_template_path(template)].each do |path|
        template
        get path
        expect(response.body).to include(duplicate_admin_inventory_manufacturing_template_path(template))
      end
    end

    it "is hidden from and refused to someone who may not manage inventory" do
      template
      allow_any_instance_of(InventoryPolicy).to receive(:create?).and_return(false)

      [admin_inventory_manufacturing_templates_path, admin_inventory_manufacturing_template_path(template)].each do |path|
        get path
        expect(response.body).not_to include(duplicate_admin_inventory_manufacturing_template_path(template))
      end
      expect { post duplicate_admin_inventory_manufacturing_template_path(template) }
        .not_to change(ManufacturingTemplate, :count)
    end
  end

  it "renders the new form with searchable ingredient pickers" do
    get new_admin_inventory_manufacturing_template_path
    expect(response).to have_http_status(:ok)
    # Ingredient pickers are the shared searchable-select combobox, wired to the
    # manufacturing-units controller, with options supplied at the form level.
    expect(response.body).to include("data-controller=\"searchable-select\"")
    expect(response.body).to include("manufacturing-units#lineChanged")
    expect(response.body).to include("data-searchable-select-options")
    # Dynamic add/remove: a cloneable template and an add-line control wired to
    # the manufacturing-units controller.
    expect(response.body).to include("manufacturing-units#add")
    expect(response.body).to include("data-manufacturing-units-target=\"template\"")
    expect(response.body).to include("NEW_RECORD")
  end

  it "seeds exactly one blank input line on the new form" do
    get new_admin_inventory_manufacturing_template_path
    expect(controller.instance_variable_get(:@template).manufacturing_template_lines.size).to eq(1)
  end

  it "creates a template with multiple dynamically-added input lines" do
    other = create(:ingredient, company: company, ingredient_category: category, name: "Salt")

    expect {
      post admin_inventory_manufacturing_templates_path, params: {
        manufacturing_template: {
          name: "Spice Mix", output_ingredient_id: output.id, yield_quantity: 5,
          yield_unit: output.unit, active: true,
          manufacturing_template_lines_attributes: {
            "0" => { ingredient_id: input.id, quantity_used: 2, unit: input.unit },
            "1712345678900" => { ingredient_id: other.id, quantity_used: 1, unit: other.unit }
          }
        }
      }
    }.to change(ManufacturingTemplateLine, :count).by(2)

    expect(ManufacturingTemplate.find_by(name: "Spice Mix").manufacturing_template_lines.count).to eq(2)
  end

  it "sends the old edit link to the template page, whose Details tab is the edit form" do
    template = ManufacturingTemplate.create!(company: company, name: "Sauce", yield_quantity: 1,
      active: false, output_ingredient: output, yield_unit: output.unit)
    template.manufacturing_template_lines.create!(ingredient: input, quantity_used: 2, unit: input.unit)

    get edit_admin_inventory_manufacturing_template_path(template)
    expect(response).to redirect_to(admin_inventory_manufacturing_template_path(template))

    get admin_inventory_manufacturing_template_path(template), headers: tab_frame
    expect(response).to have_http_status(:ok)
    form = Nokogiri::HTML(response.body).at_css(%(form[action="#{admin_inventory_manufacturing_template_path(template)}"]))
    expect(form).to be_present
    expect(form["data-turbo-frame"]).to eq("_top")
    expect(response.body).to include("manufacturing-units#outputChanged")
  end

  it "renders the page as three tabs, with no record-production form" do
    template = ManufacturingTemplate.create!(company: company, name: "Sauce", yield_quantity: 1,
      active: false, output_ingredient: output, yield_unit: output.unit)
    template.manufacturing_template_lines.create!(ingredient: input, quantity_used: 2, unit: input.unit)
    template.update!(active: true)

    get admin_inventory_manufacturing_template_path(template)
    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    frame = doc.at_css("turbo-frame##{Admin::Inventory::ManufacturingTemplatesController::TAB_FRAME}")
    expect(frame["src"]).to eq(admin_inventory_manufacturing_template_path(template))
    expect(doc.css("nav a").map { |a| a.text.strip }).to include(
      *%w[details locations runs history].map { |tab| I18n.t("inventory.manufacturing.templates.tabs.#{tab}") }
    )
    expect(doc.at_css("form[action*='production']")).to be_nil
    expect(response.body).not_to include("runs_count")
  end

  it "lists the template's production runs on the Runs tab" do
    kitchen = create(:location, :central_kitchen, company: company)
    template = ManufacturingTemplate.create!(company: company, name: "Sauce", yield_quantity: 1,
      active: false, output_ingredient: output, yield_unit: output.unit)
    template.manufacturing_template_lines.create!(ingredient: input, quantity_used: 1, unit: input.unit)
    template.update!(active: true)
    post production_run_path(template), params: { location_id: kitchen.id, runs_count: 1, shelf_life_days: 3 }
    run = ManufacturingRun.last

    get admin_inventory_manufacturing_template_path(template, tab: "runs"), headers: tab_frame
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(run.run_number)
    expect(response.body).to include(admin_inventory_manufacturing_run_path(run))
  end

  it "redraws the whole page with the Details tab and its errors when a save fails" do
    template = ManufacturingTemplate.create!(company: company, name: "Sauce", yield_quantity: 1,
      active: false, output_ingredient: output, yield_unit: output.unit)

    patch admin_inventory_manufacturing_template_path(template), params: { manufacturing_template: { name: "" } }

    expect(response).to have_http_status(:unprocessable_entity)
    doc = Nokogiri::HTML(response.body)
    frame = doc.at_css("turbo-frame##{Admin::Inventory::ManufacturingTemplatesController::TAB_FRAME}")
    expect(frame["src"]).to be_nil
    expect(frame.at_css("[role=alert]")).to be_present
  end

  describe "printable sign-off sheet" do
    let!(:salt) { create(:ingredient, company: company, ingredient_category: category, name: "Salt") }

    def template_named(name, active: true)
      t = ManufacturingTemplate.create!(company: company, name: name, yield_quantity: 2.5,
        active: false, output_ingredient: output, yield_unit: output.unit, notes: "Stir well")
      t.manufacturing_template_lines.create!(ingredient: input, quantity_used: 1.25, unit: input.unit)
      t.manufacturing_template_lines.create!(ingredient: salt, quantity_used: 0.1, unit: salt.unit)
      t.update!(active: true) if active
      t
    end

    it "prints one template's inputs, output and sign-off lines on an A4 page" do
      template = template_named("Sauce")

      get print_admin_inventory_manufacturing_template_path(template)

      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      sheets = doc.css("[data-testid=manufacturing-template-sheet]")
      expect(sheets.size).to eq(1)
      text = sheets.first.text
      expect(text).to include("Sauce", "Tomato", "Salt", "Sauce Base", "1.25", "0.1", "2.5", "Stir well")
      expect(doc.at_css("[data-controller=auto-print]")).to be_present
      expect(doc.css("[data-testid=print-signatures] div").map { |d| d.text.strip }).to eq(
        [I18n.t("inventory.manufacturing.templates.sheet.prepared_by"),
         I18n.t("inventory.manufacturing.templates.sheet.approved_by")]
      )
    end

    it "prints every active template, one per page, and leaves inactive ones out" do
      template_named("Sauce")
      template_named("Marinade")
      template_named("Old recipe", active: false)

      get print_all_admin_inventory_manufacturing_templates_path

      expect(response).to have_http_status(:ok)
      sheets = Nokogiri::HTML(response.body).css("[data-testid=manufacturing-template-sheet]")
      expect(sheets.size).to eq(2)
      expect(sheets.map(&:text).join).to include("Sauce", "Marinade")
      expect(response.body).not_to include("Old recipe")
      expect(sheets.last["style"]).to include("break-before: page")
    end
  end
end
