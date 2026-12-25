# frozen_string_literal: true

# The checkout's one-time code, so sending again after a lost reply opens the
# request that already arrived. Empty on requests from before this.
class AddSubmissionKeyToOnlineOrderRequests < ActiveRecord::Migration[7.1]
  def change
    add_column :online_order_requests, :submission_key, :string
    # Not unique: a request that was rejected or expired may be sent again.
    add_index :online_order_requests, %i[location_id submission_key], where: "submission_key IS NOT NULL"
  end
end
