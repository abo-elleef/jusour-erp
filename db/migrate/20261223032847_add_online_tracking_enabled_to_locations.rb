# frozen_string_literal: true

# Whether customers of this branch see the live stages of an online order
# (OnlineOrderTracking). Off until the branch's staff agree to mark them.
class AddOnlineTrackingEnabledToLocations < ActiveRecord::Migration[7.1]
  def change
    add_column :locations, :online_tracking_enabled, :boolean, default: false, null: false
  end
end
