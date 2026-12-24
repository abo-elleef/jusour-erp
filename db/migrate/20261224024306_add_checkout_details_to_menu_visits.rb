# frozen_string_literal: true

# Why a checkout on the public menu was not sent: what was chosen, the last field
# touched and the refusals shown. Field names and codes only, never what was typed.
class AddCheckoutDetailsToMenuVisits < ActiveRecord::Migration[7.1]
  def change
    change_table :menu_visits, bulk: true do |t|
      t.string :fulfillment
      t.string :last_field
      t.string :last_refusal
      t.jsonb :refusals, null: false, default: {}
    end
  end
end
