# frozen_string_literal: true

require "rails_helper"

# The payroll export must open correctly in Microsoft Excel: Arabic readable and
# one value per column, whatever the Windows list separator is.
RSpec.describe "Monthly payroll export", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner)   { create(:user, :owner, company: company) }
  let!(:mona)   { create(:user, company: company, role: "cashier", name: "منى", monthly_salary_cents: 300_000) }

  before { sign_in owner }

  def decoded(body)
    bytes = body.b
    expect(bytes[0, 2]).to eq("\xFF\xFE".b)
    bytes[2..].force_encoding(Encoding::UTF_16LE).encode(Encoding::UTF_8)
  end

  it "sends tab-separated UTF-16LE with a BOM" do
    get admin_accounting_monthly_payroll_export_path(payroll_month: Date.current.strftime("%Y-%m"))

    expect(response).to have_http_status(:ok)
    expect(response.headers["Content-Type"]).to include("utf-16le")
    rows = CSV.parse(decoded(response.body), col_sep: "\t")
    expect(rows.first.size).to eq(9)
    expect(rows.map(&:first)).to include("منى")
    expect(rows.find { |r| r.first == "منى" }[1]).to eq("3000.00")
  end

  it "uses the same format for the index .csv format" do
    get admin_accounting_monthly_payroll_path(format: :csv, payroll_month: Date.current.strftime("%Y-%m"))

    expect(response).to have_http_status(:ok)
    expect(CSV.parse(decoded(response.body), col_sep: "\t").first.size).to eq(9)
  end
end
