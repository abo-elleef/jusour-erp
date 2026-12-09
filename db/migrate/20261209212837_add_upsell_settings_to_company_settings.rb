# frozen_string_literal: true

# Upsell settings (UpsellSettings): on/off per channel, how many suggestions the
# popup shows (1-4), and on the POS whether Place, Charge or both open it.
class AddUpsellSettingsToCompanySettings < ActiveRecord::Migration[7.1]
  def change
    change_table :company_settings, bulk: true do |t|
      t.boolean :upsell_pos_enabled, default: true, null: false
      t.boolean :upsell_call_center_enabled, default: true, null: false
      t.boolean :upsell_online_enabled, default: true, null: false
      t.integer :upsell_max_shown, default: 4, null: false
      t.string :upsell_pos_trigger, default: "both", null: false
    end
  end
end
