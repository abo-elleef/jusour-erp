# frozen_string_literal: true

require "rails_helper"
require "csv"

RSpec.describe "The admin drawer day view", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveSupport::Testing::TimeHelpers

  around { |example| travel_to(Time.zone.local(2026, 6, 10, 12, 0, 0)) { example.run } }

  let(:company) { create(:company) }
  let!(:branch) { create(:location, company: company, name: "Branch A") }
  let!(:other_branch) { create(:location, company: company, name: "Branch B") }
  let(:manager) { create(:user, :manager, company: company) }
  let!(:till_one) do
    Treasury.create!(company: company, name: "Till 1", treasury_type: "cash_drawer",
      balance_cents: 0, opening_balance_cents: 0)
  end
  let!(:till_two) do
    Treasury.create!(company: company, name: "Till 2", treasury_type: "cash_drawer",
      balance_cents: 0, opening_balance_cents: 0)
  end

  before do
    Current.company = company
    sign_in manager
  end

  def shift(treasury:, cash: 0, location: branch)
    session = CashDrawerSession.create!(
      company: company, user: create(:user, company: company), treasury: treasury,
      location: location, session_date: Date.current, opening_float_cents: 10_000, status: "open"
    )
    if cash.positive?
      order = create(:order, user: session.user, company: company, location: location,
                             status: "completed", total_cents: cash)
      create(:payment, order: order, amount_cents: cash, status: "completed",
                       payment_method: "cash", cash_drawer_session: session)
    end
    session
  end

  it "summarises the day's shifts for a branch" do
    shift(treasury: till_one, cash: 5_000)
    shift(treasury: till_two, cash: 3_000)

    get admin_accounting_cash_drawer_index_path(date: Date.current, location_id: branch.id)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(I18n.t("accounting.cash_drawer.day_summary"))
    expect(response.body).to include(I18n.t("accounting.cash_drawer.still_open", count: 2))
  end

  it "narrows to a single drawer when one is chosen" do
    shift(treasury: till_one, cash: 5_000)
    shift(treasury: till_two, cash: 3_000)

    get admin_accounting_cash_drawer_index_path(
      date: Date.current, location_id: branch.id, treasury_id: till_one.id
    )

    expect(response.body).to include(I18n.t("accounting.cash_drawer.still_open", count: 1))
  end

  it "offers the drawer filter with an all-drawers option" do
    get admin_accounting_cash_drawer_index_path(date: Date.current, location_id: branch.id)

    expect(response.body).to include(I18n.t("accounting.cash_drawer.all_drawers"))
    expect(response.body).to include("Till 1")
  end

  it "localises the drawer status instead of falling back to humanize" do
    shift(treasury: till_one)

    get admin_accounting_cash_drawer_index_path(date: Date.current, location_id: branch.id, locale: :ar)

    expect(response.body).to include(I18n.t("accounting.cash_drawer.statuses.open", locale: :ar))
  end

  describe "exports" do
    it "downloads the filtered shifts as CSV with a totals line" do
      shift(treasury: till_one, cash: 5_000)
      shift(treasury: till_two, cash: 3_000, location: other_branch)

      get admin_accounting_cash_drawer_index_path(date: Date.current, location_id: branch.id, format: :csv)

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/csv")
      expect(response.headers["Content-Disposition"]).to include("cash-drawer-#{Date.current}.csv")
      rows = CSV.parse(response.body.delete_prefix("\uFEFF"))
      expect(rows.first).to include("Branch A")
      # title, header, one shift, totals, a blank line, then the four day takings lines
      expect(rows.size).to eq(9)
      expect(rows[2]).to include("Branch A", "Till 1", "50.00")
      expect(rows[3].first).to eq(I18n.t("accounting.cash_drawer.table_total"))
      expect(rows[3]).to include("50.00")
      expect(rows.last).to eq([I18n.t("accounting.cash_drawer.actual_takings"), "50.00"])
      expect(rows.flatten).not_to include("Till 2")
    end

    it "leaves an uncounted drawer's counted and variance blank rather than zero" do
      shift(treasury: till_one, cash: 5_000)

      get admin_accounting_cash_drawer_index_path(date: Date.current, format: :csv)

      shift_row = CSV.parse(response.body.delete_prefix("\uFEFF"))[2]
      expect(shift_row[9]).to be_nil
      expect(shift_row[10]).to be_nil
    end

    it "offers CSV and Print links that keep the filters" do
      get admin_accounting_cash_drawer_index_path(date: Date.current, location_id: branch.id)

      page = Nokogiri::HTML(response.body)
      csv_link = page.at_css("a[href*='.csv']")
      print_link = page.at_css("a[href*='print=1']")
      expect(csv_link["href"]).to include("location_id=#{branch.id}")
      expect(print_link["href"]).to include("location_id=#{branch.id}")
      expect(print_link["target"]).to eq("_blank")
    end

    it "opens the print dialog in print mode" do
      get admin_accounting_cash_drawer_index_path(date: Date.current, print: 1)

      expect(response.body).to include('data-controller="auto-print"')
    end
  end

  describe "the table's totals row" do
    def totals_row
      Nokogiri::HTML(response.body).at_css("table tfoot tr")
    end

    it "sums the shifts of every branch when no branch is chosen" do
      shift(treasury: till_one, cash: 5_000)
      shift(treasury: till_two, cash: 3_000, location: other_branch)

      get admin_accounting_cash_drawer_index_path(date: Date.current)

      expect(totals_row.text).to include(I18n.t("accounting.cash_drawer.table_total"))
      expect(totals_row.text).to include(ApplicationController.helpers.format_amount(8_000))
    end

    it "sums only the chosen branch's shifts" do
      shift(treasury: till_one, cash: 5_000)
      shift(treasury: till_two, cash: 3_000, location: other_branch)

      get admin_accounting_cash_drawer_index_path(date: Date.current, location_id: branch.id)

      expect(totals_row.text).to include(ApplicationController.helpers.format_amount(5_000))
      expect(totals_row.text).not_to include(ApplicationController.helpers.format_amount(8_000))
    end

    it "is left out when there are no shifts" do
      get admin_accounting_cash_drawer_index_path(date: Date.current)

      expect(totals_row).to be_nil
    end
  end

  describe "across every branch" do
    it "defaults to all branches rather than whichever comes first" do
      shift(treasury: till_one, cash: 5_000)
      shift(treasury: till_two, cash: 3_000, location: other_branch)

      get admin_accounting_cash_drawer_index_path(date: Date.current)

      expect(response.body).to include(I18n.t("accounting.cash_drawer.still_open", count: 2))
      expect(response.body).to include("Branch A")
      expect(response.body).to include("Branch B")
    end

    it "offers the all-branches option in the filter" do
      get admin_accounting_cash_drawer_index_path(date: Date.current)

      expect(response.body).to include(I18n.t("accounting.cash_drawer.all_locations"))
    end

    it "still narrows to one branch when one is chosen" do
      shift(treasury: till_one, cash: 5_000)
      shift(treasury: till_two, cash: 3_000, location: other_branch)

      get admin_accounting_cash_drawer_index_path(date: Date.current, location_id: branch.id)

      expect(response.body).to include(I18n.t("accounting.cash_drawer.still_open", count: 1))
    end

    it "combines a branch and a drawer filter" do
      shift(treasury: till_one, cash: 5_000)
      shift(treasury: till_two, cash: 3_000)
      shift(treasury: till_one, cash: 9_000, location: other_branch)

      get admin_accounting_cash_drawer_index_path(
        date: Date.current, location_id: branch.id, treasury_id: till_one.id
      )

      expect(response.body).to include(I18n.t("accounting.cash_drawer.still_open", count: 1))
    end
  end

  describe "receipt-size day totals print" do
    def close!(session)
      session.update!(status: "reconciled", expected_cash_cents: 15_000, counted_cash_cents: 15_000, variance_cents: 0)
    end

    it "prints the branch day on 80mm paper once every drawer is closed" do
      close!(shift(treasury: till_one, cash: 5_000))
      close!(shift(treasury: till_two, cash: 3_000))
      shift(treasury: till_one, cash: 9_000, location: other_branch) # still open, other branch

      get admin_accounting_cash_drawer_index_path(date: Date.current, location_id: branch.id)
      expect(response.body).to include("print=receipt")

      get admin_accounting_cash_drawer_index_path(date: Date.current, location_id: branch.id, print: "receipt")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("size: 80mm 100mm")
      expect(response.body).to include(I18n.t("accounting.cash_drawer.receipt.title"))
      expect(response.body).to include("80.00") # 50 + 30 for Branch A only
    end

    it "is refused while a drawer of the shown day is still open" do
      close!(shift(treasury: till_one, cash: 5_000))
      shift(treasury: till_two, cash: 3_000, location: other_branch)

      get admin_accounting_cash_drawer_index_path(date: Date.current)
      expect(response.body).not_to include("print=receipt")

      get admin_accounting_cash_drawer_index_path(date: Date.current, print: "receipt")
      expect(response).to redirect_to(admin_accounting_cash_drawer_index_path(date: Date.current))
      expect(flash[:alert]).to eq(I18n.t("accounting.cash_drawer.print_receipt_closed_only"))
    end
  end
end
