# frozen_string_literal: true

require "rails_helper"

RSpec.describe Inventory::NotifyPriceChangeJob, type: :job do
  let(:category) { create(:ingredient_category) }
  let(:ingredient) { create(:ingredient, ingredient_category: category, name: "Tomatoes") }
  let(:supplier) { Supplier.create!(name: "Fresh Farms", lead_time_days: 2, company: Current.company) }
  let(:invoice) do
    VendorInvoice.create!(supplier: supplier, user: create(:user), location: create(:location),
      invoice_number: "VI-TEST-1", invoice_date: Date.current, received_on: Date.current)
  end

  let!(:owner) { create(:user, :owner) }
  let!(:manager) { create(:user, role: "manager") }
  let!(:cashier) { create(:user, role: "cashier") }

  it "notifies owners and managers (not cashiers) with the price-change details" do
    expect {
      described_class.perform_now(ingredient.id, supplier.id, 200, 250, invoice.id)
    }.to change(Notification, :count).by(2)

    expect(Notification.where(recipient: cashier)).to be_empty

    note = Notification.find_by(recipient: owner)
    expect(note.notification_type).to eq("inventory")
    expect(note.params["message_key"]).to eq("price_change")
    params = note.params["message_params"]
    expect(params["name"]).to eq("Tomatoes")
    expect(params["supplier"]).to eq("Fresh Farms")
    expect(params["old_price_cents"].to_d).to eq(200)
    expect(params["new_price_cents"].to_d).to eq(250)
    expect(params["percent"].to_f).to eq(25.0)
    expect(params["direction"]).to eq("up")
    expect(params["invoice_number"]).to eq("VI-TEST-1")
  end

  it "reports a drop with a downward direction" do
    described_class.perform_now(ingredient.id, supplier.id, 200, 150, invoice.id)

    params = Notification.find_by(recipient: owner).params["message_params"]
    expect(params["direction"]).to eq("down")
    expect(params["percent"].to_f).to eq(25.0)
  end

  it "does nothing when the baseline price is zero" do
    expect {
      described_class.perform_now(ingredient.id, supplier.id, 0, 250, invoice.id)
    }.not_to change(Notification, :count)
  end

  describe "an ingredient kept in a small unit" do
    let(:ingredient) { create(:ingredient, ingredient_category: category, name: "Flour", unit: "ml") }

    def add_unit(name, factor, purchase: false)
      ingredient.ingredient_units.create!(unit: name, base_units_per_unit: factor, purchase_unit: purchase,
        company: Current.company)
    end

    def alert(old_cents, new_cents)
      described_class.perform_now(ingredient.id, supplier.id, old_cents.to_d, new_cents.to_d, invoice.id)
      Notification.find_by(recipient: owner)
    end

    # Through a real view: the message links to the ingredient, vendor and invoice.
    def text(note)
      I18n.with_locale(:en) do
        ApplicationController.render(inline: "<%= strip_tags(notification_message(note)) %>", locals: { note: note })
      end
    end

    it "quotes the purchase unit even when a bigger unit exists" do
      add_unit("liters", 1000, purchase: true)
      add_unit("gallons", 3785)

      note = alert("2.125", "2.25")

      expect(note.params["message_params"]).to include("price_unit" => "liters", "direction" => "up")
      expect(note.params["message_params"]["percent"].to_f).to eq(5.9)
      label = I18n.t("inventory.unit_labels.liters", locale: :en)
      expect(text(note)).to include("5.9%", "21.25 → 22.50 / #{label}")
    end

    it "quotes the biggest unit when there is no purchase unit" do
      add_unit("liters", 1000)
      add_unit("gallons", 3785)

      expect(alert("2.125", "2.25").params["message_params"]["price_unit"]).to eq("gallons")
    end

    it "keeps the small decimals when there is only the main unit" do
      expect(text(alert("2.125", "2.25"))).to include("0.0213 → 0.0225 / ")
    end

    it "still alerts when the old price is under one piastre" do
      add_unit("liters", 1000, purchase: true)

      expect(text(alert("0.5", "0.85"))).to include("70.0%", "5.00 → 8.50")
    end

    it "leaves no empty separator when the invoice has no number" do
      invoice.update_columns(invoice_number: "")

      expect(text(alert("2.125", "2.25"))).to end_with("(Fresh Farms)")
    end

    it "still renders alerts saved before the unit was stored" do
      note = alert("2.125", "2.25")
      old = note.params.deep_dup
      old["message_params"].merge!("old_price_cents" => 15531, "new_price_cents" => 10000)
      old["message_params"].delete("price_unit")
      note.update!(params: old)

      expect(text(note)).to include("155.31 → 100.00 (Fresh Farms, VI-TEST-1)")
    end
  end
end
