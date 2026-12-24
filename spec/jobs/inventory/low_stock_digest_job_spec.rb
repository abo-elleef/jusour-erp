# frozen_string_literal: true

require "rails_helper"

RSpec.describe Inventory::LowStockDigestJob, type: :job do
  let!(:owner) { create(:user, :owner) }
  let!(:manager) { create(:user, role: "manager") }
  let!(:super_manager) { create(:user, role: "super_manager") }
  let!(:sub_manager) { create(:user, role: "sub_manager") }
  let!(:accountant) { create(:user, role: "accountant") }

  def digests = Notification.where("params->>'message_key' = 'low_stock_digest'")

  it "sends one summary per owner, manager and accountant with the Low stock page counts" do
    create(:ingredient, name: "Rice", quantity_on_hand: 2, reorder_threshold: 5)
    create(:ingredient, name: "Buns", quantity_on_hand: 0, reorder_threshold: 5)
    create(:ingredient, name: "Oil", quantity_on_hand: 50, reorder_threshold: 5)

    expect { described_class.perform_now }.to change { digests.count }.by(5)

    expect(digests.pluck(:recipient_id)).to contain_exactly(
      owner.id, super_manager.id, manager.id, sub_manager.id, accountant.id
    )

    notification = digests.find_by!(recipient: owner)
    expect(notification.params["message_params"]).to eq("count" => 2, "out_of_stock" => 1)
    expect(notification.target_path).to eq("/admin/inventory/ingredients/low_stock")
    expect(notification.params).not_to have_key("ingredient_id")
  end

  it "sends nothing when no item is low" do
    create(:ingredient, quantity_on_hand: 50, reorder_threshold: 5)

    expect { described_class.perform_now }.not_to(change { digests.count })
  end
end
