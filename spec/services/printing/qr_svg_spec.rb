# frozen_string_literal: true

require "rails_helper"

RSpec.describe Printing::QrSvg do
  it "draws exactly the code's dark modules, inside the quiet border" do
    data = "https://www.jusour-erp.com/m/saqr/maadi?src=qr"
    qr = RQRCodeCore::QRCode.new(data, level: :q)
    svg = Nokogiri::XML(described_class.render(data)).remove_namespaces!

    drawn = svg.at_xpath("//path")["d"].scan(/M(\d+) (\d+)h(\d+)/).flat_map do |x, y, width|
      Array.new(width.to_i) { |i| [y.to_i - 4, x.to_i + i - 4] }
    end
    expected = (0...qr.module_count).to_a.product((0...qr.module_count).to_a).select { |row, col| qr.checked?(row, col) }

    expect(drawn).to match_array(expected)
    expect(svg.root["viewBox"]).to eq("0 0 #{qr.module_count + 8} #{qr.module_count + 8}")
  end
end
