class AddPosDiscountEnabledToCompanySettings < ActiveRecord::Migration[7.1]
  # Off for every company, existing ones included: an admin turns the cashier
  # discount on in Settings.
  def change
    add_column :company_settings, :pos_discount_enabled, :boolean, null: false, default: false
  end
end
