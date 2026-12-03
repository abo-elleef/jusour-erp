# frozen_string_literal: true

# Short kitchen-facing contents of a menu item ("1 beef sandwich + coleslaw + cola"),
# printed under the item on kitchen, pick and station tickets and shown on the
# kitchen display. Blank = nothing printed. Never on the customer receipt.
class AddKitchenDetailsToMenuItems < ActiveRecord::Migration[7.1]
  def change
    add_column :menu_items, :kitchen_details, :string
  end
end
