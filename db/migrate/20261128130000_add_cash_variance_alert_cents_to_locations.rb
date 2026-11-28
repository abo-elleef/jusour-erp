# frozen_string_literal: true

# Per-branch size of a drawer over/short that alerts owners and managers at close.
# Closing is never blocked by it; 1,000 EGP by default.
class AddCashVarianceAlertCentsToLocations < ActiveRecord::Migration[7.1]
  def change
    add_column :locations, :cash_variance_alert_cents, :integer, default: 100_000, null: false
  end
end
