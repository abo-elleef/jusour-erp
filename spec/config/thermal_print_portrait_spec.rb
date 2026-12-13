# frozen_string_literal: true

require "rails_helper"

# An 80mm page that is wider than tall is printed by Chrome in landscape:
# the text runs sideways along the roll (seen on a real printer with a
# one-line invoice). Both the measured page (receipt_length_controller.js)
# and the layout's fallback when the script does not run must stay portrait.
RSpec.describe "80mm thermal print stays portrait" do
  it "never sizes the measured page shorter than it is wide" do
    js = Rails.root.join("app/javascript/controllers/receipt_length_controller.js").read
    width = js[/PAGE_WIDTH_MM = (\d+)/, 1].to_i
    min_height = js[/MIN_HEIGHT_MM = (\d+)/, 1].to_i

    expect(width).to eq(80)
    expect(min_height).to be > width
    expect(js).to include("Math.max(contentMm, MIN_HEIGHT_MM)")
  end

  it "falls back to a portrait page when the script does not run" do
    layout = Rails.root.join("app/views/layouts/print_receipt.html.erb").read
    width, height = layout.match(/@page \{ size: (\d+)mm (\d+)mm;/).captures.map(&:to_i)

    expect(height).to be > width
  end

  it "keeps the receipt well inside the roll's 72mm printable width" do
    layout = Rails.root.join("app/views/layouts/print_receipt.html.erb").read
    width = layout[/body \{ width: (\d+)mm;/, 1].to_i

    expect(width).to be_between(1, 66)
  end

  it "prints everything in solid black (a thermal head has no grey)" do
    layout = Rails.root.join("app/views/layouts/print_receipt.html.erb").read

    expect(layout).to include("body, body * { color: #000 !important;")
  end
end
