# frozen_string_literal: true

# Product variants: one product sold in several versions (a composite in shades
# A1/A2/A3, gloves in sizes, burs by grit and size). Each version stays a normal
# `ingredients` row — its own stock, batches, price and history — and points at
# a `product_families` row that groups them. Every table that keys on
# ingredient_id (stock, invoices, credit notes, transfers, counts, reports) is
# untouched.
#
# - product_families: the parent, e.g. "Parion".
# - product_options: what varies, named by the company ("Shade", "Size").
# - product_option_values: the choices of one option ("A1", "A2").
# - ingredient_option_values: one value per option for each variant product.
# - option_presets: value lists a company saves to reuse on new families.
class CreateProductVariants < ActiveRecord::Migration[7.1]
  def change
    create_table :product_families, id: :uuid do |t|
      t.references :company, type: :uuid, null: false, foreign_key: true
      t.string :name, null: false
      t.references :ingredient_category, type: :uuid, foreign_key: true
      t.boolean :active, null: false, default: true
      t.timestamps
    end
    add_index :product_families, "company_id, lower((name)::text)", unique: true,
      name: "index_product_families_on_company_and_lower_name"

    create_table :product_options, id: :uuid do |t|
      t.references :product_family, type: :uuid, null: false, foreign_key: true
      t.string :name, null: false
      t.integer :position, null: false, default: 0
      t.timestamps
    end
    add_index :product_options, "product_family_id, lower((name)::text)", unique: true,
      name: "index_product_options_on_family_and_lower_name"

    create_table :product_option_values, id: :uuid do |t|
      t.references :product_option, type: :uuid, null: false, foreign_key: true
      t.string :name, null: false
      t.integer :position, null: false, default: 0
      t.timestamps
    end
    add_index :product_option_values, "product_option_id, lower((name)::text)", unique: true,
      name: "index_product_option_values_on_option_and_lower_name"

    add_reference :ingredients, :product_family, type: :uuid, foreign_key: true

    create_table :ingredient_option_values, id: :uuid do |t|
      t.references :ingredient, type: :uuid, null: false, foreign_key: true, index: false
      t.references :product_option, type: :uuid, null: false, foreign_key: true
      t.references :product_option_value, type: :uuid, null: false, foreign_key: true
      t.timestamps
    end
    add_index :ingredient_option_values, %i[ingredient_id product_option_id], unique: true,
      name: "index_ingredient_option_values_one_per_option"

    create_table :option_presets, id: :uuid do |t|
      t.references :company, type: :uuid, null: false, foreign_key: true
      t.string :name, null: false
      t.text :values, array: true, null: false, default: []
      t.timestamps
    end
    add_index :option_presets, "company_id, lower((name)::text)", unique: true,
      name: "index_option_presets_on_company_and_lower_name"
  end
end
