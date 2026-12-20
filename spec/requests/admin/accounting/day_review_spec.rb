# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Accounting day review", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let(:branch) { create(:location, company: company, name: "Maadi") }
  let(:day) { BusinessDay.today - 1 }
  let(:doors_frame) { { "Turbo-Frame" => Admin::Accounting::DayReviewController::DOORS_FRAME } }
  let(:detail_frame) { { "Turbo-Frame" => Admin::Accounting::DayReviewController::DETAIL_FRAME } }
  let!(:voided) do
    create(:order, user: owner, company: company, location: branch, status: "cancelled", business_date: day,
                   order_number: "7", subtotal_cents: 4000, total_cents: 4000, placed_at: day.in_time_zone.change(hour: 13))
  end

  before do
    Current.company = company
    sign_in owner
    create(:order, user: owner, company: company, location: branch, status: "completed", business_date: day,
                   order_number: "8", subtotal_cents: 5000, total_cents: 5000, placed_at: day.in_time_zone.change(hour: 14))
    voided.order_events.create!(event_type: "void", user: owner, description: "Customer left",
                                created_at: day.in_time_zone.change(hour: 15))
  end

  it "opens on yesterday with the doors loading lazily" do
    get admin_accounting_day_review_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(I18n.t("accounting.day_review.title"), %(type="date"), day.iso8601)
    expect(response.body).to include(%(id="#{Admin::Accounting::DayReviewController::DOORS_FRAME}"))
  end

  it "shows what needs attention and each door's figures" do
    get admin_accounting_day_review_path(date: day), headers: doors_frame
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(I18n.t("accounting.day_review.flags.voids", count: 1))
    expect(response.body).to include(I18n.t("accounting.day_review.doors.sales.title"), I18n.t("accounting.day_review.doors.cash.title"))
    expect(response.body).to include(I18n.t("accounting.day_review.flag_groups.money"))
    expect(response.body).not_to include(I18n.t("accounting.day_review.flag_groups.review"))
    expect(response.body).not_to include(%(id="#{Admin::Accounting::DayReviewController::DETAIL_FRAME}"))
  end

  it "puts the opened door's table frame under its row" do
    get admin_accounting_day_review_path(date: day, door: "sales"), headers: doors_frame
    expect(response.body).to include(%(id="#{Admin::Accounting::DayReviewController::DETAIL_FRAME}"))
  end

  it "lists the day's orders and the voids in the sales door" do
    get admin_accounting_day_review_path(date: day, door: "sales"), headers: detail_frame
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("#7", "#8", admin_order_path(voided))

    get admin_accounting_day_review_path(date: day, door: "sales", filter: "exceptions"), headers: detail_frame
    expect(response.body).to include("Customer left")
  end

  it "renders the cash door" do
    get admin_accounting_day_review_path(date: day, door: "cash", filter: "short", sort: "variance", dir: "asc"), headers: detail_frame
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(I18n.t("accounting.day_review.empty"))
  end

  it "renders every filter of the back-office doors" do
    company.update!(feature_overrides: { "ar_credit_sales" => true })
    supplier = Supplier.create!(name: "Fresh Farms", lead_time_days: 2, company: company)
    safe = Treasury.create!(company: company, name: "Safe", treasury_type: "safe", balance_cents: 0, opening_balance_cents: 0)
    Voucher.create!(company: company, direction: "payment", treasury: safe, user: owner, amount_cents: 1_234,
                    voucher_date: day - 2, party: supplier, created_at: day.in_time_zone.change(hour: 12))
    invoice = CustomerInvoice.create!(company: company, customer: create(:customer, company: company), user: owner,
                                      location: branch, invoice_date: day)
    invoice.update_columns(status: "confirmed", total_cents: 5_500)
    VendorInvoice.create!(company: company, supplier: supplier, user: owner, location: branch, invoice_number: "S-9",
                          invoice_date: day, received_on: day)

    { "vouchers" => DayReview::Doors::Vouchers::FILTERS, "receivables" => DayReview::Doors::Receivables::FILTERS,
      "payables" => DayReview::Doors::Payables::FILTERS }.each do |door, filters|
      filters.each do |filter|
        get admin_accounting_day_review_path(date: day, door: door, filter: filter, sort: "amount", dir: "asc"), headers: detail_frame
        expect(response).to have_http_status(:ok), "#{door}/#{filter}"
      end
    end

    get admin_accounting_day_review_path(date: day), headers: doors_frame
    expect(response.body).to include(I18n.t("accounting.day_review.doors.receivables.title"),
                                     I18n.t("accounting.day_review.flags.back_dated_vouchers", count: 1))
    get admin_accounting_day_review_path(date: day, door: "vouchers", filter: "back_dated"), headers: detail_frame
    expect(response.body).to include("Fresh Farms", "12.34")
    get admin_accounting_day_review_path(date: day, door: "payables"), headers: detail_frame
    expect(response.body).to include("S-9")
  end

  it "shows the entry date and time on every document, amber when entered outside the day" do
    company.update!(feature_overrides: { "ar_credit_sales" => true })
    supplier = Supplier.create!(name: "Fresh Farms", lead_time_days: 2, company: company)
    customer = create(:customer, company: company)
    safe = Treasury.create!(company: company, name: "Safe", treasury_type: "safe", balance_cents: 0, opening_balance_cents: 0)
    same_day = day.in_time_zone.change(hour: 12)
    next_day = (day + 1).in_time_zone.change(hour: 13, min: 59)
    [same_day, next_day].each_with_index do |entered, i|
      Voucher.create!(company: company, direction: "payment", treasury: safe, user: owner, amount_cents: 100,
                      voucher_date: day, party: supplier, created_at: entered)
      CustomerInvoice.create!(company: company, customer: customer, user: owner, location: branch, invoice_date: day)
                     .update_columns(status: "confirmed", total_cents: 100, created_at: entered, confirmed_at: entered)
      VendorInvoice.create!(company: company, supplier: supplier, user: owner, location: branch, invoice_number: "S-#{i}",
                            invoice_date: day, received_on: day, created_at: entered)
    end

    %w[vouchers receivables payables].each do |door|
      get admin_accounting_day_review_path(date: day, door: door), headers: detail_frame
      cells = Nokogiri::HTML(response.body).css("tbody td span")
      on_time = cells.find { |c| c.text == I18n.l(same_day, format: :short) }
      late = cells.find { |c| c.text == "#{I18n.l(next_day, format: :short)} #{I18n.t('date.abbr_day_names')[next_day.wday]}" }
      expect(on_time&.[]("class")).to eq("text-gray-600"), door
      expect(late&.[]("class")).to include("text-amber-700"), door
    end
  end

  it "renders every filter of the activities and leads doors for a distribution company" do
    company.update!(business_type: "distribution")
    noon = day.in_time_zone.change(hour: 12)
    customer = create(:customer, company: company, name: "Corner Shop", assigned_user: owner)
    CustomerActivity.create!(customer: customer, user: owner, activity_type: "call", note: "Wants a quote", occurred_at: noon)
    leads = %w[Alpha Beta Gamma].each_with_index.map do |name, i|
      Lead.create!(company: company, name: name, phone: "0101000000#{i}", source: "referral", created_by: owner, created_at: noon)
    end
    leads[0].lead_activities.create!(user: owner, activity_type: "meeting", note: "Met the manager", occurred_at: noon)
    travel_to(noon) do
      leads[1].convert!(by: owner)
      leads[2].mark_lost!(by: owner, lost_reason: "price", lost_reason_note: "Too dear")
    end

    get admin_accounting_day_review_path(date: day), headers: doors_frame
    expect(response.body).to include(I18n.t("accounting.day_review.doors.activities.title"),
                                     I18n.t("accounting.day_review.flags.leads_lost", count: 1))

    { "activities" => { "customers" => ["Corner Shop", "Wants a quote"], "leads" => ["Alpha", "Met the manager"] },
      "leads" => { "created" => ["Alpha", "Beta", "Gamma", I18n.t("sales.leads.sources.referral")], "stage_changes" => %w[Beta Gamma],
                   "converted" => ["Beta"], "lost" => ["Gamma", I18n.t("sales.leads.lost_reasons.price"), "Too dear"] } }.each do |door, filters|
      filters.each do |filter, texts|
        %w[time rep subject follow_up].each do |sort|
          get admin_accounting_day_review_path(date: day, door: door, filter: filter, sort: sort, dir: "asc"), headers: detail_frame
          expect(response).to have_http_status(:ok), "#{door}/#{filter}/#{sort}"
          expect(response.body).to include(*texts)
          expect(response.body).not_to match(/translation.missing/i)
        end
      end
    end
  end

  it "hides the activities and leads doors from a restaurant" do
    get admin_accounting_day_review_path(date: day), headers: doors_frame
    expect(response.body).not_to include("door=activities", "door=leads")
    get admin_accounting_day_review_path(date: day, door: "leads"), headers: detail_frame
    expect(response).to have_http_status(:not_found)
  end

  it "renders every filter of the inventory and staff doors" do
    ingredient = create(:ingredient, company: company, name: "Flour")
    adj = StockAdjustment.create!(ingredient: ingredient, user: owner, location: branch, quantity_delta: -2,
                                  adjustment_type: "waste_spoilage", maintain_batches: false, reason_notes: "Dropped tray")
    adj.update_columns(created_at: day.in_time_zone.change(hour: 15), unit_cost_cents: 150)
    PayrollAdjustment.create!(user: owner, recorded_by: owner, kind: "penalty", unit_type: "fixed", amount_cents: 500,
                              payroll_month: day.beginning_of_month, happened_at: day, notes: "Late twice")

    %w[inventory staff].each do |door|
      DayReview.find(door).new(date: day).filters.each do |filter|
        get admin_accounting_day_review_path(date: day, door: door, filter: filter, sort: "amount", dir: "asc"), headers: detail_frame
        expect(response).to have_http_status(:ok), "#{door}/#{filter}"
      end
    end

    get admin_accounting_day_review_path(date: day, door: "inventory", filter: "waste"), headers: detail_frame
    expect(response.body).to include("Flour", "Dropped tray", "-3.00")
    get admin_accounting_day_review_path(date: day, door: "staff", filter: "adjustments"), headers: detail_frame
    expect(response.body).to include("Late twice", "5.00")
  end

  it "renders every filter of the setup changes door" do
    travel_to(day.in_time_zone.change(hour: 14)) do
      Audited.audit_class.as_user(owner) do
        item = create(:menu_item, company: company, name: "Burger", base_price_cents: 8_500)
        item.update!(base_price_cents: 9_500)
        create(:category, company: company, name: "Gone").destroy!
      end
    end

    DayReview.find("setup").new(date: day).filters.each do |filter|
      get admin_accounting_day_review_path(date: day, door: "setup", filter: filter), headers: detail_frame
      expect(response).to have_http_status(:ok), filter
    end

    get admin_accounting_day_review_path(date: day, door: "setup", filter: "items"), headers: detail_frame
    expect(response.body).to include("Burger", "95.00")
  end

  it "hides the AR door from a restaurant" do
    get admin_accounting_day_review_path(date: day), headers: doors_frame
    expect(response.body).not_to include(I18n.t("accounting.day_review.doors.receivables.title"))
  end

  it "falls back to yesterday on a bad date" do
    get admin_accounting_day_review_path(date: "nope")
    expect(response.body).to include(day.iso8601)
  end

  it "is closed to users without report access" do
    sign_in create(:user, company: company)
    get admin_accounting_day_review_path
    expect(response).to have_http_status(:redirect)
  end
end
