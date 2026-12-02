require "csv"

# CSV that Microsoft Excel opens correctly on a double-click, on any Windows
# locale.
#
# A plain UTF-8, comma-separated file breaks in Excel in two ways:
#   * without a BOM Excel reads it in the ANSI code page, so Arabic is garbled;
#   * Excel splits on the Windows "list separator", which on Arabic (and many
#     European) locales is ";" — so every row lands in column A.
#
# Tab-separated UTF-16LE with a BOM avoids both: Excel always detects the
# encoding from that BOM and always splits Unicode text on tabs. Google Sheets
# and LibreOffice read it too.
module ExcelCsv
  UTF16LE_BOM = "\xFF\xFE".b.freeze

  private

  # Same block interface as CSV.generate; returns binary UTF-16LE bytes.
  def generate_excel_csv(&block)
    text = CSV.generate(col_sep: "\t", &block)
    UTF16LE_BOM + text.encode(Encoding::UTF_16LE).b
  end

  def send_excel_csv(data, filename:)
    send_data data, filename: filename, type: "text/csv; charset=utf-16le"
  end
end
