# frozen_string_literal: true

class AddGoogleSiteVerificationToCompanies < ActiveRecord::Migration[7.1]
  def change
    add_column :companies, :google_site_verification, :string
  end
end
