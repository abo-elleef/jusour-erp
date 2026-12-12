class AddPosDiscountRoundingDirectionToCompanySettings < ActiveRecord::Migration[7.1]
  # down = the customer's favour (as before), up = the company's, nearest.
  def change
    add_column :company_settings, :pos_discount_rounding_direction, :string, null: false, default: "down"
  end
end
