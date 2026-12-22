# frozen_string_literal: true

require "rails_helper"

RSpec.describe ApplicationHelper, "#notification_message", type: :helper do
  def message(key, params, locale: :en)
    notification = Notification.new(params: { "message_key" => key, "message_params" => params })
    I18n.with_locale(locale) { helper.notification_message(notification) }
  end

  let(:variance) do
    { "variance_cents" => 135_000, "variance_kind" => "short", "branch" => "Downtown", "name" => "Karim",
      "session_date" => "2026-12-21", "counted_cents" => 1_865_000, "expected_cents" => 2_000_000,
      "threshold_cents" => 100_000 }
  end

  it "shows the drawer date with its weekday and no time, and amounts with no currency" do
    expect(message("cash_variance", variance)).to eq(
      "Cash shortage of 1,350.00 at Downtown — Karim's drawer on Dec 21 Mon. " \
      "Counted 18,650.00, expected 20,000.00 (alert limit 1,000.00)."
    )
  end

  it "does the same in Arabic" do
    text = message("cash_variance", variance, locale: :ar)

    expect(text).to include("1,350.00", "21 ديسمبر")
    expect(text).not_to include("00:00")
    expect(text).not_to include("ج.م")
  end

  it "shows a batch's expiry date with no time" do
    text = message("batch_expiring", { "name" => "Milk", "ref" => "B1", "expires_on" => "2026-12-25",
                                       "remaining" => 3, "unit" => "kg" })

    expect(text).to include("expires on Dec 25 Fri.")
  end

  it "shows a web order's total and a supplier's balance with no currency" do
    expect(message("storefront_order_received", { "customer" => "Mona", "total_cents" => 125_000 }))
      .to eq("New web order from Mona — 1,250.00.")
    expect(message("vendor_balance_negative", { "supplier" => "Delta", "invoice_number" => "V-1", "balance_cents" => -5_000 }))
      .to include("paid ahead by 50.00")
  end
end
