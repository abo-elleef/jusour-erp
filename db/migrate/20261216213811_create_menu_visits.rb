# frozen_string_literal: true

# Visits to the public branch menu, and the visit each online order came from.
class CreateMenuVisits < ActiveRecord::Migration[7.1]
  def change
    create_table :menu_visits, id: :uuid do |t|
      t.references :company, type: :uuid, null: false, foreign_key: true, index: false
      t.references :location, type: :uuid, null: false, foreign_key: true, index: false
      t.string :visitor_id, null: false
      t.string :source, null: false, default: "direct"
      t.integer :furthest_step, null: false, default: 0
      t.boolean :ordering_open, null: false, default: false
      t.date :business_date, null: false
      t.datetime :started_at, null: false
      t.datetime :last_seen_at, null: false
      t.timestamps
    end
    add_index :menu_visits, %i[company_id business_date]
    add_index :menu_visits, %i[company_id visitor_id started_at]
    add_index :menu_visits, %i[location_id visitor_id last_seen_at]

    add_reference :online_order_requests, :menu_visit, type: :uuid, foreign_key: { on_delete: :nullify }
  end
end
