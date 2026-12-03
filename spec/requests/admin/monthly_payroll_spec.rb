# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Accounting::MonthlyPayroll", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveSupport::Testing::TimeHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }

  before { Current.company = company }

  # The export is UTF-16LE with a BOM (see ExcelCsv); decode it for assertions.
  def excel_csv_text
    response.body.b[2..].force_encoding(Encoding::UTF_16LE).encode(Encoding::UTF_8)
  end

  describe "GET /admin/accounting/monthly_payroll" do
    before { sign_in owner }

    it "renders the monthly payroll page" do
      create(:user, company: company, role: "cashier", monthly_salary_cents: 300_000)

      get admin_accounting_monthly_payroll_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("accounting.monthly_payroll.title"))
    end

    it "defaults to the previous month through the 5th of the new month" do
      travel_to Date.new(2026, 8, 1) do
        get admin_accounting_monthly_payroll_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include('value="2026-07"')
      end
    end

    it "defaults to the current month from the 6th onward" do
      travel_to Date.new(2026, 8, 6) do
        get admin_accounting_monthly_payroll_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include('value="2026-08"')
      end
    end

    it "flags rows that need review and can show only those" do
      present = company.attendance_statuses.find_by!(code: "present")
      flagged = create(:user, company: company, role: "cashier", name: "Flagged Fatma",
                              monthly_salary_cents: 300_000, employment_start_on: Date.new(2026, 1, 1))
      clean = create(:user, company: company, role: "cashier", name: "Clean Karim",
                            monthly_salary_cents: 300_000, employment_start_on: Date.new(2026, 1, 1))
      30.times do |i|
        StaffAttendance.create!(company: company, user: clean, recorded_by: owner,
                                attendance_status: present, date: Date.new(2026, 6, 1) + i.days)
      end

      get admin_accounting_monthly_payroll_path, params: { payroll_month: "2026-06" }
      expect(response.body).to include(I18n.t("accounting.monthly_payroll.review.card_title"))
      expect(response.body).to include(I18n.t("accounting.monthly_payroll.review.no_attendance"))
      expect(response.body).to include(">#{flagged.name}</a>", ">#{clean.name}</a>")
      expect(response.body).to include(admin_user_path(flagged, tab: "statement"))

      get admin_accounting_monthly_payroll_path, params: { payroll_month: "2026-06", review: "1" }
      expect(response.body).to include(">#{flagged.name}</a>")
      expect(response.body).not_to include(">#{clean.name}</a>")
    end

    it "labels a fixed-salary employee instead of flagging missing attendance" do
      create(:user, company: company, role: "cashier", name: "Fixed Farid", monthly_salary_cents: 300_000,
                    employment_start_on: Date.new(2026, 1, 1))
      allow_any_instance_of(User).to receive(:attendance_paid?).and_return(false) # rubocop:disable RSpec/AnyInstance

      get admin_accounting_monthly_payroll_path, params: { payroll_month: "2026-06" }

      expect(response.body).to include(I18n.t("accounting.monthly_payroll.fixed_salary"))
      expect(response.body).not_to include(I18n.t("accounting.monthly_payroll.review.no_attendance"))
    end

    it "renders staff salary portal links for the selected month" do
      staff = create(:user, company: company, role: "cashier", monthly_salary_cents: 300_000,
                            employment_start_on: Date.new(2026, 1, 1))

      get admin_accounting_monthly_payroll_path, params: { payroll_month: "2026-07" }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("accounting.monthly_payroll.salary_link"))
      expect(response.body).to include(
        staff_payroll_url(token: staff.payroll_access_token, payroll_month: "2026-07")
      )
    end

    it "shows base salary and attendance pay side by side" do
      create(:user, company: company, role: "cashier", monthly_salary_cents: 300_000)

      get admin_accounting_monthly_payroll_path, params: { payroll_month: "2026-07" }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("accounting.monthly_payroll.base_salary"))
      expect(response.body).to include(I18n.t("accounting.monthly_payroll.attendance_pay"))
    end

    it "filters staff by location" do
      downtown = create(:location, company: company, name: "Downtown")
      uptown = create(:location, company: company, name: "Uptown")
      branch_staff = create(:user, company: company, name: "Branch Cashier", role: "cashier",
                            monthly_salary_cents: 300_000, all_locations: false)
      branch_staff.locations = [downtown]
      other_staff = create(:user, company: company, name: "Other Branch", role: "cashier",
                           monthly_salary_cents: 300_000, all_locations: false)
      other_staff.locations = [uptown]

      get admin_accounting_monthly_payroll_path,
        params: { payroll_month: Date.current.strftime("%Y-%m"), location_id: downtown.id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to match(%r{font-medium w-48[^"]*">\s*<a [^>]*>Branch Cashier</a>})
      expect(response.body).not_to match(%r{font-medium w-48[^"]*">\s*<a [^>]*>Other Branch</a>})
    end

    it "sorts rows by net pay descending" do
      create(:user, company: company, name: "Lower Paid", role: "cashier", monthly_salary_cents: 100_000)
      create(:user, company: company, name: "Higher Paid", role: "kitchen", monthly_salary_cents: 400_000)

      # The current month: from the 1st to the 5th the page defaults to last
      # month, when staff created today weren't employed yet.
      get admin_accounting_monthly_payroll_path,
        params: { payroll_month: Date.current.strftime("%Y-%m"), sort: "net_pay_cents", direction: "desc" }

      expect(response).to have_http_status(:ok)
      expect(response.body.index("Higher Paid")).to be < response.body.index("Lower Paid")
    end

    it "shows the whole month's pay to pay, with no deduction for an older advance" do
      payroll_month = Date.current.beginning_of_month
      staff = create(:user, company: company, name: "Advance Taker", role: "cashier",
                     monthly_salary_cents: 300_000, balance_deduction_cents: 50_000)
      safe = Treasury.create!(company: company, name: "Safe", treasury_type: "safe",
                              opening_balance_cents: 2_000_000, balance_cents: 2_000_000)
      Accounting::RecordVoucherService.new(direction: Voucher::PAYMENT, treasury: safe, user: owner,
                                           amount_cents: 1_200_000, voucher_date: payroll_month - 1.month,
                                           party_type: "User", party_id: staff.id).call

      get admin_accounting_monthly_payroll_path, params: { payroll_month: payroll_month.strftime("%Y-%m") }

      row_doc = Nokogiri::HTML(response.body).at_css("td.font-medium", text: "Advance Taker").parent
      payout_cell = row_doc.css("td")[7]
      expect(payout_cell.text).to include("3,000.00")
    end

    it "waives penalties beyond the month's pay instead of showing them as owed" do
      payroll_month = Date.current.beginning_of_month
      staff = create(:user, company: company, name: "Over Penalized", role: "cashier",
                     monthly_salary_cents: 300_000)
      PayrollAdjustment.create!(
        user: staff,
        recorded_by: owner,
        kind: "penalty",
        unit_type: "fixed",
        amount_cents: 350_000,
        payroll_month: payroll_month,
        happened_at: Date.current
      )

      get admin_accounting_monthly_payroll_path, params: { payroll_month: payroll_month.strftime("%Y-%m") }

      expect(response).to have_http_status(:ok)
      row_doc = Nokogiri::HTML(response.body).at_css("td.font-medium", text: "Over Penalized").parent
      expect(row_doc.text).to include(I18n.t("staff.payroll.waiver.waived", amount: "500.00"))
      payout_cell = row_doc.css("td")[7]
      expect(payout_cell.text).to include("0.00")
      expect(payout_cell.text).not_to include(I18n.t("staff.wages_ledger.they_owe"))
    end
  end

  describe "GET /admin/accounting/monthly_payroll/export" do
    before { sign_in owner }

    it "exports CSV with base salary and attendance pay columns" do
      create(:user, company: company, role: "cashier", monthly_salary_cents: 300_000)

      get admin_accounting_monthly_payroll_export_path, params: { payroll_month: "2026-07" }

      expect(response).to have_http_status(:ok)
      expect(response.headers["Content-Disposition"]).to include("monthly-payroll-2026-07.csv")
      expect(excel_csv_text).to include(I18n.t("accounting.monthly_payroll.base_salary"))
      expect(excel_csv_text).to include(I18n.t("accounting.monthly_payroll.attendance_pay"))
    end

    it "exports zero remaining pay when penalties beyond the month's pay are waived" do
      payroll_month = Date.current.beginning_of_month
      staff = create(:user, company: company, name: "Over Penalized", role: "cashier",
                     monthly_salary_cents: 300_000)
      PayrollAdjustment.create!(
        user: staff,
        recorded_by: owner,
        kind: "penalty",
        unit_type: "fixed",
        amount_cents: 350_000,
        payroll_month: payroll_month,
        happened_at: Date.current
      )

      get admin_accounting_monthly_payroll_export_path, params: { payroll_month: payroll_month.strftime("%Y-%m") }

      expect(response).to have_http_status(:ok)
      rows = CSV.parse(excel_csv_text, col_sep: "\t")
      row = rows.find { |r| r[0] == "Over Penalized" }
      totals_row = rows.last

      expect(row[8]).to eq("0.00")
      expect(totals_row[8]).to eq("0.00")
    end

    it "includes the location slug in the filename when filtered" do
      downtown = create(:location, company: company, name: "Downtown", slug: "downtown")
      create(:location, company: company, name: "Uptown", slug: "uptown")
      create(:user, company: company, role: "cashier", monthly_salary_cents: 300_000)

      get admin_accounting_monthly_payroll_export_path,
        params: { payroll_month: "2026-07", location_id: downtown.id }

      expect(response).to have_http_status(:ok)
      expect(response.headers["Content-Disposition"]).to include("monthly-payroll-2026-07-downtown.csv")
    end

    it "includes company-wide in the filename for that filter" do
      create(:location, company: company, name: "Downtown")
      create(:location, company: company, name: "Uptown")
      create(:user, company: company, role: "cashier", monthly_salary_cents: 300_000, all_locations: true)

      get admin_accounting_monthly_payroll_export_path,
        params: { payroll_month: "2026-07", location_id: StaffLocationFilter::COMPANY_WIDE_FILTER }

      expect(response).to have_http_status(:ok)
      expect(response.headers["Content-Disposition"]).to include("monthly-payroll-2026-07-company-wide.csv")
    end
  end
end
