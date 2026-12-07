# frozen_string_literal: true

class AddAddressToLeads < ActiveRecord::Migration[7.1]
  def change
    add_column :leads, :address, :text
  end
end
