# frozen_string_literal: true

require "rqrcode_core"

module Printing
  # A QR code as an SVG for a page printed from the browser. One path of
  # horizontal bars rather than a square per module: squares side by side can
  # show hairline gaps on paper. Sized by the page's CSS.
  module QrSvg
    module_function

    QUIET_MODULES = 4 # the white border scanners need around the code

    # Level Q survives a quarter of the code being damaged: these hang on walls
    # and stand on tables.
    def render(data)
      qr = RQRCodeCore::QRCode.new(data, level: :q)
      size = qr.module_count + (QUIET_MODULES * 2)
      "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 #{size} #{size}\" shape-rendering=\"crispEdges\" " \
        "aria-hidden=\"true\"><rect width=\"#{size}\" height=\"#{size}\" fill=\"#fff\"/>" \
        "<path d=\"#{bars(qr)}\" fill=\"#000\"/></svg>".html_safe
    end

    def bars(qr)
      qr.modules.each_with_index.flat_map do |row, y|
        x = 0
        row.chunk_while { |a, b| a == b }.filter_map do |run|
          start = x
          x += run.size
          "M#{start + QUIET_MODULES} #{y + QUIET_MODULES}h#{run.size}v1h-#{run.size}z" if run.first
        end
      end.join
    end
  end
end
