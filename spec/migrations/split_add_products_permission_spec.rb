# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20261216074912_split_add_products_permission")

RSpec.describe SplitAddProductsPermission do
  let(:company) { create(:company) }

  before { Current.company = company }

  def migrate!(direction = :up)
    ActiveRecord::Migration.suppress_messages { described_class.new.public_send(direction) }
  end

  it "lets whoever could add and edit products keep doing both, and nobody else" do
    editor = Role.create!(company: company, name: "Editor", permissions: %w[inventory:view inventory:edit_products])
    viewer = Role.create!(company: company, name: "Viewer", permissions: %w[inventory:view])

    2.times { migrate! }

    expect(editor.reload.permission_keys).to match_array(%w[inventory:view inventory:edit_products inventory:add_products])
    expect(viewer.reload.permission_keys).to eq(%w[inventory:view])

    migrate!(:down)
    expect(editor.reload.permission_keys).to match_array(%w[inventory:view inventory:edit_products])
  end
end
