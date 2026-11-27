# frozen_string_literal: true

require "rails_helper"

RSpec.describe ApplicationHelper, "#stock_adjustment_reason", type: :helper do
  let(:branch) { create(:location) }
  let(:user) { create(:user, company: Current.company) }
  let(:bread) { create(:ingredient, quantity_on_hand: 0) }

  def movement(notes, **attrs)
    StockAdjustment.create!(ingredient: bread, user: user, location: branch, quantity_delta: 1,
      adjustment_type: "manual_add", reason_notes: notes, **attrs)
  end

  it "links the whole reason to the movement's source" do
    order = create(:order, user: user, location: branch)
    html = helper.stock_adjustment_reason(movement("Auto-deducted from Order 7", source: order))

    expect(html).to include(%(href="#{admin_order_path(order)}"))
    expect(html).to include("Auto-deducted from Order 7")
  end

  it "links a document number typed into a hand-made reason and keeps the rest as text" do
    transfer = create(:stock_transfer, transfer_number: "ST-2026-00748")
    html = helper.stock_adjustment_reason(movement("فرق تحويل #{transfer.transfer_number} بعد الجرد"))

    expect(html).to include(%(href="#{admin_inventory_stock_transfer_path(transfer)}"))
    expect(html).to start_with("فرق تحويل ")
    expect(html).to end_with(" بعد الجرد")
  end

  it "leaves a document number that matches nothing as plain text" do
    expect(helper.stock_adjustment_reason(movement("ضبط بعد فاتورة VI-2026-00360"))).to eq("ضبط بعد فاتورة VI-2026-00360")
  end
end
