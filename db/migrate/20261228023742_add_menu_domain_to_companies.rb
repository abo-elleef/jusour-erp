# frozen_string_literal: true

class AddMenuDomainToCompanies < ActiveRecord::Migration[7.1]
  def change
    add_column :companies, :menu_domain, :string
    add_index :companies, "lower(menu_domain)", unique: true, where: "menu_domain IS NOT NULL",
      name: "index_companies_on_lower_menu_domain"
  end
end
