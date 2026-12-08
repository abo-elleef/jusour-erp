# frozen_string_literal: true

# Returning a bundle on a credit note. Bundles come back whole only: the row
# says which invoice bundle and how many, and normal credit note lines point
# back at it (one per product), so restocking, totals and the reports keep
# reading product lines as they always have.
class CreateCreditNoteBundles < ActiveRecord::Migration[7.1]
  def change
    create_table :credit_note_bundles, id: :uuid do |t|
      t.references :credit_note, type: :uuid, null: false, foreign_key: true
      t.references :customer_invoice_bundle, type: :uuid, null: false, foreign_key: true
      t.integer :quantity, null: false, default: 1
      t.string :name, null: false
      t.integer :position, null: false, default: 0
      t.timestamps
    end

    add_reference :credit_note_lines, :credit_note_bundle, type: :uuid, foreign_key: true, index: true
  end
end
