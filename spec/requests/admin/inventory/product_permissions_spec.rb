# frozen_string_literal: true

require "rails_helper"

# What each small inventory permission opens, and that nothing else does.
RSpec.describe "Product permissions", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }

  # Ahead of the let! record below, which needs the tenant set to resolve its unit.
  before { Current.company = company }

  let(:category) { IngredientCategory.create!(name: "Composites", position: 1, company: company) }
  let(:location) { create(:location, :central_kitchen, company: company) }
  let!(:product) do
    Ingredient.create!(name: "Filtek", ingredient_category: category, unit: "kg", company: company,
      reorder_threshold: 2, max_quantity: 20, cost_per_unit_cents: 77_713, selling_price_cents: 99_137, quantity_on_hand: 0)
  end

  def user_with(*keys)
    Current.company = company
    role = Role.create!(company: company, name: "Custom #{SecureRandom.hex(3)}",
      permissions: ["inventory:view"] + keys.map { |key| "inventory:#{key}" })
    create(:user, company: company, role: "custom", role_id: role.id, all_locations: true)
  end

  def update_everything
    Current.company = company
    patch admin_inventory_ingredient_path(product), params: { ingredient: {
      name: "Renamed", reorder_threshold: "5", max_quantity: "50", cost_per_unit_dollars: "1.25",
      selling_price_pounds: "2.50", quantity_on_hand: "999",
      ingredient_units_attributes: { "0" => { unit_id: company.units.where.not(id: product.unit_id).first.id, base_units_per_unit: "3" } }
    } }
    product.reload
  end

  def changed_fields
    before = { name: "Filtek", reorder_threshold: 2, max_quantity: 20, cost_per_unit_cents: 77_713, selling_price_cents: 99_137, quantity_on_hand: 0 }
    update_everything
    fields = before.reject { |field, value| product.public_send(field) == value }.keys
    fields << :units if product.ingredient_units.any?
    fields
  end

  describe "editing" do
    {
      %w[edit_products] => %i[name],
      %w[edit_units] => %i[units],
      %w[edit_levels] => %i[reorder_threshold max_quantity],
      %w[view_costs edit_costs] => %i[cost_per_unit_cents],
      %w[view_prices edit_prices] => %i[selling_price_cents],
      %w[view_costs view_prices] => [],
      # Changing a figure needs the right to see it.
      %w[edit_costs edit_prices] => [],
      # Nor do the older, broader keys open a product.
      %w[manage settings adjust_stock transfer_stock delete_products add_products] => []
    }.each do |keys, fields|
      it "#{keys.join(" + ")} changes #{fields.presence&.join(", ") || "nothing"}" do
        sign_in user_with(*keys)
        expect(changed_fields).to match_array(fields)

        get edit_admin_inventory_ingredient_path(product)
        expect(response).to have_http_status(fields.any? ? :ok : :redirect)
      end
    end

    it "shows only the fields the person may change" do
      sign_in user_with("edit_products")
      get edit_admin_inventory_ingredient_path(product)
      page = Nokogiri::HTML(response.body)
      names = page.css("[name^='ingredient[']").map { |field| field["name"] }
      expect(names).to include("ingredient[name]")
      expect(names.grep(/cost|price|threshold|max_quantity|on_hand|unit/)).to be_empty
    end

    it "never offers or accepts on-hand when editing, even for the owner" do
      sign_in create(:user, :owner, company: company)
      get edit_admin_inventory_ingredient_path(product)
      expect(response.body).not_to include("ingredient[quantity_on_hand]")

      update_everything
      expect(product).to have_attributes(name: "Renamed", quantity_on_hand: 0)
    end
  end

  describe "adding" do
    let(:attributes) do
      { name: "Venus", ingredient_category_id: category.id, unit_id: product.unit_id, quantity_on_hand: "3",
        reorder_threshold: "7", cost_per_unit_dollars: "5", selling_price_pounds: "9" }
    end

    it "takes the opening quantity, and money and levels only with their permissions" do
      sign_in user_with("add_products")
      get new_admin_inventory_ingredient_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("ingredient[quantity_on_hand]")
      expect(response.body).not_to include("ingredient[cost_per_unit_dollars]", "ingredient[selling_price_pounds]")

      post admin_inventory_ingredients_path, params: { ingredient: attributes, stock_location_id: location.id }
      expect(Ingredient.find_by!(name: "Venus")).to have_attributes(
        quantity_on_hand: 3, reorder_threshold: 0, cost_per_unit_cents: 0, selling_price_cents: 0
      )
    end

    it "fills in the details, which need edit_products to change later" do
      sign_in user_with("add_products")
      post admin_inventory_ingredients_path, params: { ingredient: attributes.merge(code: "VEN-1"), stock_location_id: location.id }
      venus = Ingredient.find_by!(name: "Venus")
      expect(venus).to have_attributes(code: "VEN-1", ingredient_category_id: category.id)

      patch admin_inventory_ingredient_path(venus), params: { ingredient: { name: "Renamed" } }
      expect(venus.reload.name).to eq("Venus")
    end

    it "offers the new button only with add_products" do
      { "edit_products" => false, "add_products" => true }.each do |key, offered|
        sign_in user_with(key)
        get admin_inventory_ingredients_path
        expect(response.body.include?(%(href="#{new_admin_inventory_ingredient_path}"))).to be(offered), key
      end
    end

    it "is refused without add_products, even to someone who edits products" do
      sign_in user_with("edit_products", "edit_units", "edit_levels", "view_costs", "edit_costs", "settings", "manage")
      get new_admin_inventory_ingredient_path
      expect(response).to have_http_status(:redirect)
      expect { post admin_inventory_ingredients_path, params: { ingredient: attributes, stock_location_id: location.id } }
        .not_to change(Ingredient, :count)
    end
  end

  describe "deleting" do
    it "deletes a product that was never used, with its setup rows" do
      supplier = Supplier.create!(name: "Nile", company: company)
      SupplierIngredient.create!(supplier: supplier, ingredient: product, price_cents: 100)
      sign_in user_with("delete_products")
      get admin_inventory_ingredient_path(product)
      expect(response.body).to include(%(data-delete-product="#{product.id}"))

      expect { delete admin_inventory_ingredient_path(product) }.to change(Ingredient, :count).by(-1)
      expect(SupplierIngredient.where(ingredient_id: product.id)).to be_empty
    end

    it "keeps a product with stock movements and says to make it inactive" do
      sign_in create(:user, :owner, company: company)
      post adjust_admin_inventory_ingredient_path(product), params: {
        location_id: location.id, quantity_delta: "5", unit: "kg", adjustment_type: "manual_add", reason_notes: "in"
      }
      expect(StockAdjustment.where(ingredient: product)).to exist
      get admin_inventory_ingredient_path(product)
      expect(response.body).not_to include("data-delete-product")

      expect { delete admin_inventory_ingredient_path(product) }.not_to change(Ingredient, :count)
      expect(flash[:alert]).to include(I18n.t("activerecord.errors.models.ingredient.attributes.base.used_cannot_delete", locale: :ar))
      expect(StockAdjustment.where(ingredient: product)).to exist
    end

    it "keeps a product that only appears in a recipe or an invoice" do
      ManufacturingTemplate.new(company: company, name: "Mix", output_ingredient: product).save!(validate: false)
      expect(product.deletable?).to be(false)
      expect(product.destroy).to be(false)
    end

    it "is refused without delete_products, whatever else the person may edit" do
      sign_in user_with("edit_products", "edit_units", "edit_levels", "settings", "manage")
      get admin_inventory_ingredient_path(product)
      expect(response.body).not_to include("data-delete-product")
      expect { delete admin_inventory_ingredient_path(product) }.not_to change(Ingredient, :count)
    end
  end

  # Every table that points at a product is either counted as use or is setup
  # that goes with it, so a new table can't quietly reopen the delete crash.
  it "knows every table that references a product" do
    connection = ActiveRecord::Base.connection
    referencing = connection.tables.select { |table| connection.column_exists?(table, :ingredient_id) }
    counted = Ingredient::USAGE_MODELS.map { |name| name.constantize.table_name }
    setup = %w[ingredient_units ingredient_locations ingredient_location_accesses ingredient_option_values
               supplier_ingredients storefront_listings]
    expect(referencing).to match_array(counted + setup)
  end

  describe "stock" do
    def adjust!
      post adjust_admin_inventory_ingredient_path(product), params: {
        location_id: location.id, quantity_delta: "5", unit: "kg", adjustment_type: "manual_add", reason_notes: "in"
      }
    end

    it "is adjusted with adjust_stock only" do
      sign_in user_with("manage", "settings", "transfer_stock", "edit_products")
      expect { adjust! }.not_to change(StockAdjustment, :count)

      sign_in user_with("adjust_stock")
      get admin_inventory_ingredient_path(product)
      expect(response.body).to include("adjust-stock-modal")
      expect { adjust! }.to change(StockAdjustment, :count).by(1)
    end

    it "is transferred with transfer_stock only" do
      sign_in user_with("manage", "adjust_stock")
      get new_admin_inventory_stock_transfer_path
      expect(response).to have_http_status(:redirect)
      get admin_inventory_stock_transfers_path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(new_admin_inventory_stock_transfer_path)

      sign_in user_with("transfer_stock")
      get new_admin_inventory_stock_transfer_path
      expect(response).to have_http_status(:ok)
    end

    it "has its branch levels changed with edit_levels, not by the role's name" do
      row = IngredientLocation.create!(ingredient: product, location: location, quantity_on_hand: 0, reorder_threshold: 1)
      change_level = lambda do |value|
        patch admin_location_ingredient_path(location, product), params: { ingredient_location: { reorder_threshold: value } }
        row.reload.reorder_threshold
      end

      manager = create(:user, :manager, company: company)
      role = Role.find_by!(company: company, key: "manager")
      role.update!(permissions: role.permission_keys - ["inventory:edit_levels"])
      sign_in manager
      expect(change_level.call("4")).to eq(1)

      sign_in user_with("edit_levels")
      expect(change_level.call("6")).to eq(6)
    end
  end

  it "keeps the suppliers of a product with the setup key, and leaves an unseen price alone" do
    supplier = Supplier.create!(name: "Nile", company: company)
    sign_in user_with("settings", "edit_products")
    post admin_inventory_ingredient_supplier_ingredients_path(product),
      params: { supplier_ingredient: { supplier_id: supplier.id, price_dollars: "1" } }
    link = product.supplier_ingredients.sole
    expect(link.price_cents).to eq(77_713)

    patch admin_inventory_ingredient_supplier_ingredient_path(product, link),
      params: { supplier_ingredient: { vendor_sku: "FZ", price_dollars: "1" } }
    expect(link.reload).to have_attributes(vendor_sku: "FZ", price_cents: 77_713)
  end

  it "uses the family's current price for new variants when the person may not set prices" do
    family = ProductFamily.create!(company: company, name: "Filtek")
    option = family.product_options.create!(name: "Shade")
    a1, a2 = %w[A1 A2].map { |name| option.product_option_values.create!(name: name) }
    sign_in create(:user, :owner, company: company)
    post admin_inventory_product_family_variants_path(family), params: { variant: { ingredient_id: product.id, values: { option.id => a1.id } } }

    # New variants are new products, so editing is not enough.
    generate = lambda do
      post generate_admin_inventory_product_family_path(family),
        params: { combinations: [ProductFamily.combination_key([a2.id])], price_pounds: "1" }
    end
    sign_in user_with("edit_products")
    get admin_inventory_product_family_path(family)
    expect(response.body).not_to include('id="add-variants"')
    expect(&generate).not_to change(Ingredient, :count)

    sign_in user_with("add_products")
    get admin_inventory_product_family_path(family)
    expect(response.body).to include('id="add-variants"')
    generate.call
    expect(Ingredient.find_by!(name: "Filtek A2").selling_price_cents).to eq(99_137)
    patch prices_admin_inventory_product_family_path(family), params: { price_pounds: "1" }
    expect(product.reload.selling_price_cents).to eq(99_137)
  end
end
