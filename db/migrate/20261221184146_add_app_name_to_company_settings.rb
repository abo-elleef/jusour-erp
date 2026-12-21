# frozen_string_literal: true

# The name under the icon when the company's staff install the app on a phone
# (InstalledApp). Blank = the company name.
class AddAppNameToCompanySettings < ActiveRecord::Migration[7.1]
  def change
    add_column :company_settings, :app_name, :string, default: "", null: false
  end
end
