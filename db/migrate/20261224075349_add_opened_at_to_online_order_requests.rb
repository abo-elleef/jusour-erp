# frozen_string_literal: true

# When a cashier first opened a waiting online order. The blocking panel on the
# branch's registers only shows for orders nobody has opened yet.
class AddOpenedAtToOnlineOrderRequests < ActiveRecord::Migration[7.1]
  def change
    add_column :online_order_requests, :opened_at, :datetime
  end
end
