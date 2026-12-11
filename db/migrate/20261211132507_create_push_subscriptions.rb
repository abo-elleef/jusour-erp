# frozen_string_literal: true

# One row per device (phone, tablet or browser) that accepted push
# notifications for a user. The endpoint is the address the browser's push
# service gave that device; it is unique, so a shared device that another user
# signs in on moves to that user rather than notifying both.
class CreatePushSubscriptions < ActiveRecord::Migration[7.1]
  def change
    create_table :push_subscriptions, id: :uuid do |t|
      t.references :company, type: :uuid, null: false, foreign_key: true
      t.references :user, type: :uuid, null: false, foreign_key: true
      t.text :endpoint, null: false
      t.string :p256dh_key, null: false
      t.string :auth_key, null: false
      t.string :locale
      t.string :user_agent
      t.datetime :last_used_at
      t.timestamps
    end
    add_index :push_subscriptions, :endpoint, unique: true
  end
end
