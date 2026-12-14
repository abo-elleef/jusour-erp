# frozen_string_literal: true

require "rails_helper"

RSpec.describe Printing::Escpos::QrRaster do
  let(:url) { "https://www.jusour-erp.com/receipts/abcdefghijklmnopqrstuv" }

  def header(bytes)
    bytes.byteslice(0, 8).unpack("a4vv")
  end

  it "is a full-width GS v 0 image, square and centred, on 80 mm paper" do
    bytes = described_class.escpos(url, doc_width: 42)
    command, width_bytes, height = header(bytes)
    expect(command).to eq("\x1Dv0\x00".b)
    expect(width_bytes).to eq(72) # 576 dots
    expect(bytes.bytesize).to eq(8 + (72 * height))

    # The first dark dot of the finder pattern sits as far from the left edge as
    # the code's right edge is from the right one.
    first_dark_row = (0...height).find { |r| bytes.byteslice(8 + (r * 72), 72).bytes.any?(&:positive?) }
    row = bytes.byteslice(8 + (first_dark_row * 72), 72).unpack1("B*")
    left = row.index("1")
    right = row.length - 1 - row.rindex("1")
    expect((left - right).abs).to be <= 8
    expect(height).to be_between(200, 260)
  end

  it "fits 58 mm paper" do
    _, width_bytes, height = header(described_class.escpos(url, doc_width: 32))
    expect(width_bytes).to eq(48)
    expect(height).to be < 384
  end
end
