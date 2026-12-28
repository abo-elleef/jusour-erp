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
#
# Admin::BaseController includes this, so every admin CSV download is converted
# on its way out: controllers build ordinary CSV and call send_data as usual.
module ExcelCsv
  UTF16LE_BOM = "\xFF\xFE".b.freeze
  UTF8_BOM = "\uFEFF"
  CONTENT_TYPE = "text/csv; charset=utf-16le"

  # Ordinary comma-separated UTF-8 CSV (with or without a BOM) to the bytes
  # Excel wants. Data that is already converted is returned untouched.
  def self.convert(data)
    return data if data.b.start_with?(UTF16LE_BOM)

    text = data.dup.force_encoding(Encoding::UTF_8).delete_prefix(UTF8_BOM)
    encode(CSV.generate(col_sep: "\t") { |out| CSV.parse(text) { |row| out << row } })
  end

  def self.encode(text)
    UTF16LE_BOM + text.encode(Encoding::UTF_16LE).b
  end

  private

  # Same block interface as CSV.generate; returns binary UTF-16LE bytes.
  def generate_excel_csv(&block)
    ExcelCsv.encode(CSV.generate(col_sep: "\t", &block))
  end

  def send_excel_csv(data, filename:)
    send_data data, filename: filename, type: CONTENT_TYPE
  end

  def send_data(data, options = {})
    return super unless csv_download?(options)

    super(ExcelCsv.convert(data), options.merge(type: CONTENT_TYPE))
  end

  def csv_download?(options)
    options[:type].to_s.start_with?("text/csv") || options[:filename].to_s.downcase.end_with?(".csv")
  end
end
