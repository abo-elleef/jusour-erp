# frozen_string_literal: true

# Daily totals per landing page and ad source: how often it was opened, and how
# often WhatsApp was tapped. Totals only, nothing about the visitor.
class CreateLandingCounts < ActiveRecord::Migration[7.1]
  def change
    create_table :landing_counts, id: :uuid do |t|
      t.string :page, null: false
      t.string :source, null: false
      t.date :counted_on, null: false
      t.integer :visits, null: false, default: 0
      t.integer :whatsapp_clicks, null: false, default: 0
      t.timestamps
      t.index %i[counted_on page source], unique: true
    end
  end
end
