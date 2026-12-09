# frozen_string_literal: true

# What the upsell popup showed and what was added on the online menu or the
# call-center screen ({ "shown" => [rule ids], "accepted" => [rule ids] }).
# Turned into UpsellEvents when a cashier accepts the request and the order exists.
class AddUpsellToOnlineOrderRequests < ActiveRecord::Migration[7.1]
  def change
    add_column :online_order_requests, :upsell, :jsonb, default: {}, null: false
  end
end
