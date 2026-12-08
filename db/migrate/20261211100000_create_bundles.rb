# frozen_string_literal: true

# Bazzar (distribution) bundles: a fixed-price set of products that is only
# sold whole. On an invoice a bundle becomes a customer_invoice_bundles row
# plus normal product lines that point back at it, so stock, COGS and the
# sales reports keep reading product lines as they always have.
class CreateBundles < ActiveRecord::Migration[7.1]
  def change
    create_table :bundles, id: :uuid do |t|
      t.references :company, type: :uuid, null: false, foreign_key: true
      t.string :name, null: false
      t.string :name_ar, null: false, default: ""
      t.text :description, null: false, default: ""
      t.bigint :price_cents, null: false, default: 0
      t.boolean :active, null: false, default: true
      t.date :starts_on
      t.date :ends_on
      t.timestamps
    end
    add_index :bundles, %i[company_id name], unique: true

    create_table :bundle_items, id: :uuid do |t|
      t.references :bundle, type: :uuid, null: false, foreign_key: true
      t.references :ingredient, type: :uuid, null: false, foreign_key: true
      t.integer :quantity, null: false, default: 1
      t.integer :position, null: false, default: 0
      t.timestamps
    end

    # One bundle as sold on one invoice. Name and price are copied when it is
    # added, so a later change to the bundle never rewrites a draft or a
    # confirmed invoice.
    create_table :customer_invoice_bundles, id: :uuid do |t|
      t.references :customer_invoice, type: :uuid, null: false, foreign_key: true
      t.references :bundle, type: :uuid, null: false, foreign_key: true
      t.integer :quantity, null: false, default: 1
      t.string :name, null: false
      t.bigint :unit_price_cents, null: false, default: 0
      t.integer :position, null: false, default: 0
      t.timestamps
    end

    add_reference :customer_invoice_lines, :customer_invoice_bundle, type: :uuid, foreign_key: true, index: true
  end
end
