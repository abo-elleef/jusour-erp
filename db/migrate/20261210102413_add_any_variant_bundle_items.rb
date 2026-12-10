# frozen_string_literal: true

# A bundle item can be "any version of a product family" (e.g. 4 composites,
# any shade) instead of one product. The shades are picked where the bundle is
# sold or returned:
#   - customer_invoice_bundles.variant_picks / credit_note_bundles.variant_picks:
#     { family_id => { "per" => units per bundle, "picks" => { ingredient_id => units } } }
#   - customer_invoice_lines.bundle_family_id: which family item a bundle line
#     fills, so lines of a picked version are told apart from a fixed item.
class AddAnyVariantBundleItems < ActiveRecord::Migration[7.1]
  def change
    change_column_null :bundle_items, :ingredient_id, true
    add_reference :bundle_items, :product_family, type: :uuid, foreign_key: true, index: true
    add_check_constraint :bundle_items,
      "(ingredient_id IS NULL) <> (product_family_id IS NULL)", name: "bundle_items_one_target"

    add_column :customer_invoice_bundles, :variant_picks, :jsonb, null: false, default: {}
    add_column :credit_note_bundles, :variant_picks, :jsonb, null: false, default: {}
    add_reference :customer_invoice_lines, :bundle_family, type: :uuid, index: true,
      foreign_key: { to_table: :product_families }
  end
end
