# frozen_string_literal: true

# A branch may let cashiers reopen a placed, unpaid order without the edit PIN
# when they only add to it. The PIN is then asked at "Update order", and only if
# an item placed before was removed, lowered or made cheaper. edit_baseline is
# the placed basket, saved when the order is reopened, that the update is
# compared against.
class AddAddOnlyEditsWithoutPin < ActiveRecord::Migration[7.1]
  def change
    add_column :locations, :add_only_edits_without_pin, :boolean, default: false, null: false
    add_column :orders, :edit_baseline, :jsonb
  end
end
