# frozen_string_literal: true

# How each branch or kitchen uses a manufacturing template: automatic, or not
# made there. No row means recorded by hand, as before. Runs the system records
# by itself are marked automatic.
class CreateManufacturingTemplateLocations < ActiveRecord::Migration[7.1]
  def change
    create_table :manufacturing_template_locations, id: :uuid do |t|
      t.references :manufacturing_template, type: :uuid, null: false, foreign_key: true, index: false
      t.references :location, type: :uuid, null: false, foreign_key: true
      t.string :mode, null: false, default: "manual"
      t.date :automatic_since
      t.timestamps
      t.index %i[manufacturing_template_id location_id], unique: true,
              name: "index_mfg_template_locations_on_template_and_location"
    end

    add_column :manufacturing_runs, :automatic, :boolean, null: false, default: false
  end
end
