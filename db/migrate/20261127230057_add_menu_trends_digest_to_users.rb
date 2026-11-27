# frozen_string_literal: true

# Whether an owner gets the weekly Menu trends email. On by default; the link
# at the bottom of every email turns it off.
class AddMenuTrendsDigestToUsers < ActiveRecord::Migration[7.1]
  def change
    add_column :users, :menu_trends_digest, :boolean, null: false, default: true
  end
end
