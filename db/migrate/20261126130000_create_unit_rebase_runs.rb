# frozen_string_literal: true

# One "convert approved" press on the units setup page: which ingredients were
# asked for, and what happened to each (done / failed with the reason).
class CreateUnitRebaseRuns < ActiveRecord::Migration[7.1]
  def change
    create_table :unit_rebase_runs, id: :uuid do |t|
      t.references :company, type: :uuid, null: false, foreign_key: true
      t.references :user, type: :uuid, null: false, foreign_key: true
      t.string :status, null: false, default: "queued"
      t.jsonb :items, null: false, default: []
      t.jsonb :results, null: false, default: []
      t.datetime :started_at
      t.datetime :finished_at
      t.timestamps
    end
    add_index :unit_rebase_runs, %i[company_id created_at]
  end
end
