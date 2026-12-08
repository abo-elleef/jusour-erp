# frozen_string_literal: true

# Bundles on the storefront: a bundle can be published with its own page
# (/bundles/:slug), Arabic description and photos (Active Storage, no column).
class AddStorefrontFieldsToBundles < ActiveRecord::Migration[7.1]
  def change
    add_column :bundles, :storefront_published, :boolean, null: false, default: false
    add_column :bundles, :slug, :string
    add_column :bundles, :description_ar, :text, null: false, default: ""
    add_index :bundles, %i[company_id slug], unique: true, where: "slug IS NOT NULL"
  end
end
