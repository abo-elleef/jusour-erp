# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin CSV downloads in Excel", type: :request do
  include Devise::Test::IntegrationHelpers

  def decode(bytes)
    CSV.parse(bytes.byteslice(2..).force_encoding(Encoding::UTF_16LE).encode(Encoding::UTF_8), col_sep: "\t")
  end

  it "converts an ordinary export on its way out, Arabic included" do
    company = create(:company)
    Current.company = company
    create(:customer, company: company, name: "محمد, الدقي")
    sign_in create(:user, :owner, company: company)

    get admin_customers_path(format: :csv)

    expect(response.headers["Content-Type"]).to eq("text/csv; charset=utf-16le")
    expect(response.body.b).to start_with("\xFF\xFE".b)
    expect(decode(response.body.b).flatten).to include("محمد, الدقي")
  end

  describe "ExcelCsv.convert" do
    let(:rows) { [["الاسم", "ملاحظة"], ["a,b", "tab\there"], ["quote \" mark", "two\nlines"], [nil, ""], ["1234.50", "-3"]] }
    let(:csv) { CSV.generate { |out| rows.each { |row| out << row } } }

    it "keeps every cell exactly as it was" do
      expect(decode(ExcelCsv.convert(csv))).to eq(rows)
    end

    it "does not leave a second BOM in the first cell" do
      expect(ExcelCsv.convert("\uFEFF#{csv}")).to eq(ExcelCsv.convert(csv))
    end

    it "leaves converted data alone" do
      once = ExcelCsv.convert(csv)
      expect(ExcelCsv.convert(once)).to eq(once)
    end
  end
end
