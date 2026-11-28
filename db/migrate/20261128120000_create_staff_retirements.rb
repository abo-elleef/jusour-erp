# frozen_string_literal: true

# A staff member leaving the distribution sales area for good: who took over
# their work, when, and how many of each thing moved (Staff::Retirement).
class CreateStaffRetirements < ActiveRecord::Migration[7.1]
  def change
    create_table :staff_retirements, id: :uuid do |t|
      t.references :company, type: :uuid, null: false, foreign_key: true
      t.references :user, type: :uuid, null: false, foreign_key: true
      t.references :successor, type: :uuid, null: false, foreign_key: { to_table: :users }
      t.references :retired_by, type: :uuid, null: false, foreign_key: { to_table: :users }
      t.date :retired_on, null: false
      t.text :note
      t.jsonb :handed_over, null: false, default: {}
      t.timestamps
    end
  end
end
