# frozen_string_literal: true

require "rqrcode_core"

module Printing
  module Escpos
    # A QR code as an ESC/POS GS v 0 raster image, drawn in Ruby (no ImageMagick):
    # each module is a square of dots, centred on a full-width strip like the
    # logo (ArabicImageRenderer.render_logo_png), so it prints the same on every
    # printer that prints the logo. Used for the claim QR on the receipt.
    module QrRaster
      module_function

      QUIET_MODULES = 4 # the white border scanners need around the code
      WIDTH_SHARE = 0.42 # of the paper width; ~30 mm on 80 mm paper
      MIN_DOTS_PER_MODULE = 3

      def escpos(data, doc_width: 42)
        px_width = ArabicImageRenderer::PAPER_PX_WIDTH.fetch(doc_width, 576)
        qr = RQRCodeCore::QRCode.new(data, level: :m)
        modules = qr.module_count + (QUIET_MODULES * 2)
        scale = [(px_width * WIDTH_SHARE / modules).floor, MIN_DOTS_PER_MODULE].max
        size = modules * scale
        left = (px_width - size) / 2

        rows = Array.new(modules) do |r|
          bits = Array.new(modules) { |c| dark?(qr, r - QUIET_MODULES, c - QUIET_MODULES) ? "1" : "0" }
          line = ("0" * left) + bits.map { |bit| bit * scale }.join
          [line.ljust(px_width, "0")].pack("B*")
        end
        data_bytes = rows.flat_map { |row| [row] * scale }.join

        out = +"\x1D\x76\x30\x00".b
        out << [px_width / 8].pack("v") << [size].pack("v")
        out << data_bytes.b
      end

      # The same code as an SVG, for the print preview (Admin::PrintDebugController).
      def svg(data)
        qr = RQRCodeCore::QRCode.new(data, level: :m)
        size = qr.module_count + (QUIET_MODULES * 2)
        cells = qr.module_count.times.flat_map do |r|
          qr.module_count.times.filter_map do |c|
            "<rect x='#{c + QUIET_MODULES}' y='#{r + QUIET_MODULES}' width='1' height='1'/>" if qr.checked?(r, c)
          end
        end
        "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 #{size} #{size}' width='160' height='160' " \
          "shape-rendering='crispEdges'><rect width='#{size}' height='#{size}' fill='#fff'/>#{cells.join}</svg>"
      end

      def dark?(qr, row, col)
        return false if row.negative? || col.negative? || row >= qr.module_count || col >= qr.module_count

        qr.checked?(row, col)
      end
    end
  end
end
