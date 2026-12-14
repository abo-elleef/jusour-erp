# frozen_string_literal: true

# The audits table is shared by every company. Day Review's Setup changes door
# reads one company's changes for one day, so each audit row now carries its
# company, indexed with the time it was written.
#
# Backfill is raw SQL (no app models): first the associated record (every
# audited model is associated with the company or with a parent that has one),
# then the audited record itself, then the company_id a destroy audit kept in
# its snapshot, then the company of the user who made the change. Rows none of these can place stay NULL and are reported.
class AddCompanyIdToAudits < ActiveRecord::Migration[7.1]
  disable_ddl_transaction!

  # Parents audits are associated with, whose table has company_id.
  PARENTS = {
    "CustomerInvoice" => "customer_invoices",
    "Ingredient" => "ingredients",
    "MenuItem" => "menu_items",
    "Modifier" => "modifiers",
    "ManufacturingTemplate" => "manufacturing_templates",
    "ProductFamily" => "product_families",
    "Bundle" => "bundles"
  }.freeze

  # Audited models whose own table has company_id (fallback when the parent is gone).
  AUDITED_WITH_COMPANY = {
    "Bundle" => "bundles", "Category" => "categories", "CombinationRecipe" => "combination_recipes",
    "CombinationRecipeLine" => "combination_recipe_lines", "CustomerInvoice" => "customer_invoices",
    "Expense" => "expenses", "ExpenseCategory" => "expense_categories", "Income" => "incomes",
    "IncomeCategory" => "income_categories", "Ingredient" => "ingredients",
    "IngredientCategory" => "ingredient_categories", "Lead" => "leads",
    "ManufacturingTemplate" => "manufacturing_templates", "MenuItem" => "menu_items",
    "ModifierRecipe" => "modifier_recipes", "OptionPreset" => "option_presets",
    "ProductFamily" => "product_families", "Storefront" => "storefronts",
    "StorefrontCategory" => "storefront_categories", "StorefrontListing" => "storefront_listings",
    "StorefrontPage" => "storefront_pages", "StorefrontSection" => "storefront_sections",
    "Ticket" => "tickets", "User" => "users", "VendorCreditNote" => "vendor_credit_notes",
    "Voucher" => "vouchers"
  }.freeze

  def up
    add_column :audits, :company_id, :uuid unless column_exists?(:audits, :company_id)

    execute <<~SQL
      UPDATE audits SET company_id = associated_id
      WHERE company_id IS NULL AND associated_type = 'Company'
    SQL

    PARENTS.each do |type, table|
      next unless table_has_company?(table)

      execute <<~SQL
        UPDATE audits a SET company_id = p.company_id
        FROM #{table} p
        WHERE a.company_id IS NULL AND a.associated_type = #{quote(type)} AND p.id = a.associated_id
      SQL
    end

    execute <<~SQL
      UPDATE audits a SET company_id = pf.company_id
      FROM product_options po JOIN product_families pf ON pf.id = po.product_family_id
      WHERE a.company_id IS NULL AND a.associated_type = 'ProductOption' AND po.id = a.associated_id
    SQL

    AUDITED_WITH_COMPANY.each do |type, table|
      next unless table_has_company?(table)

      execute <<~SQL
        UPDATE audits a SET company_id = r.company_id
        FROM #{table} r
        WHERE a.company_id IS NULL AND a.auditable_type = #{quote(type)} AND r.id = a.auditable_id
      SQL
    end

    execute <<~SQL
      UPDATE audits SET company_id = (audited_changes->>'company_id')::uuid
      WHERE company_id IS NULL AND jsonb_typeof(audited_changes->'company_id') = 'string'
    SQL

    # Last resort: the company of the person who made the change (e.g. a line
    # of a draft invoice that was deleted with its invoice).
    execute <<~SQL
      UPDATE audits a SET company_id = u.company_id
      FROM users u
      WHERE a.company_id IS NULL AND a.user_type = 'User' AND u.id = a.user_id
    SQL

    add_index :audits, %i[company_id created_at], algorithm: :concurrently, if_not_exists: true

    left = select_value("SELECT COUNT(*) FROM audits WHERE company_id IS NULL").to_i
    say "audits left without a company: #{left}"
  end

  def down
    remove_index :audits, %i[company_id created_at], if_exists: true
    remove_column :audits, :company_id, if_exists: true
  end

  private

  def table_has_company?(table)
    table_exists?(table) && column_exists?(table, :company_id)
  end

  def quote(value) = connection.quote(value)
end
