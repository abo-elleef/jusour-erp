# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin customers index last invoice date", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, feature_overrides: { "ar_credit_sales" => true }) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }
  let(:label) { I18n.t("customers.table.last_invoice") }

  before do
    Current.company = company
    sign_in owner
  end

  def invoice_for(customer, date, status)
    CustomerInvoice.create!(company: company, customer: customer, user: owner,
                            location: location, invoice_date: date)
                   .tap { |i| i.update_columns(status: status) }
  end

  it "shows the newest realized invoice date, ignoring draft and void" do
    customer = create(:customer, company: company, name: "Clinic", email: nil, phone: "01011111111")
    invoice_for(customer, Date.new(2026, 3, 1), "historical")
    invoice_for(customer, Date.new(2026, 5, 10), "confirmed")
    invoice_for(customer, Date.new(2026, 6, 1), "void")
    invoice_for(customer, Date.new(2026, 7, 1), "draft")

    get admin_customers_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(label)
    expect(response.body).to include(I18n.l(Date.new(2026, 5, 10), format: :long))
    expect(response.body).not_to include(I18n.l(Date.new(2026, 7, 1), format: :long))
  end

  it "sorts by last invoice date, never-invoiced customers last" do
    old = create(:customer, company: company, name: "Old Buyer", email: nil, phone: "01022222222")
    recent = create(:customer, company: company, name: "Recent Buyer", email: nil, phone: "01033333333")
    create(:customer, company: company, name: "Never Bought", email: nil, phone: "01044444444")
    invoice_for(old, Date.new(2026, 1, 1), "confirmed")
    invoice_for(recent, Date.new(2026, 9, 1), "confirmed")

    %w[desc asc].each do |dir|
      get admin_customers_path, params: { sort: "last_invoice_date", dir: dir }
      body = response.body
      expect(body.index("Never Bought")).to be > [body.index("Old Buyer"), body.index("Recent Buyer")].max
    end
    get admin_customers_path, params: { sort: "last_invoice_date", dir: "desc" }
    expect(response.body.index("Recent Buyer")).to be < response.body.index("Old Buyer")
  end

  it "adds the column to the CSV export" do
    customer = create(:customer, company: company, name: "Clinic", email: nil, phone: "01055555555")
    invoice_for(customer, Date.new(2026, 5, 10), "confirmed")

    get admin_customers_path(format: :csv)

    expect(response.body).to include(label)
    expect(response.body).to include("2026-05-10")
  end

  it "has no column when the company does not sell on invoices" do
    company.update!(feature_overrides: { "ar_credit_sales" => false })
    create(:customer, company: company, name: "Diner", email: nil, phone: "01066666666")

    get admin_customers_path, params: { sort: "last_invoice_date" }

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include(label)
  end
end
