# frozen_string_literal: true

# Admin CSV downloads leave as tab-separated UTF-16LE for Excel (see ExcelCsv).
# This gives the file back as ordinary comma-separated UTF-8 text. Use it, not
# response.body, for any check on a CSV: against the raw bytes `not_to include`
# passes whatever the file says. A response that is not a CSV comes back as is.
module CsvExportHelpers
  def csv_body
    bytes = response.body.b
    return response.body unless bytes.start_with?(ExcelCsv::UTF16LE_BOM)

    text = bytes.byteslice(2..).force_encoding(Encoding::UTF_16LE).encode(Encoding::UTF_8)
    CSV.generate { |out| CSV.parse(text, col_sep: "\t") { |row| out << row } }
  end
end

RSpec.configure do |config|
  config.include CsvExportHelpers, type: :request
end
