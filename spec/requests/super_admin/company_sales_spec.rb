# frozen_string_literal: true

require "rails_helper"

RSpec.describe "SuperAdmin company sales figures", type: :request do
  include Devise::Test::IntegrationHelpers

  let!(:super_admin) do
    SuperAdminUser.create!(name: "Root", email: "root@example.com",
      password: "password123", password_confirmation: "password123")
  end

  before { sign_in(super_admin, scope: :super_admin_user) }

  # Two branches and two owners each: the figures must not multiply by either.
  def build_company(business_type)
    company = create(:company, business_type: business_type)
    Current.company = company
    locations = create_list(:location, 2, company: company)
    owners = create_list(:user, 2, company: company, role: "owner")
    [company, locations.first, owners.first]
  end

  def order(user, location, status, cents)
    create(:order, user: user, location: location, status: status, total_cents: cents)
  end

  # [count, revenue] as the list shows them for this company.
  def listed(company)
    get super_admin_root_path
    row = Nokogiri::HTML(response.body).css("tbody tr").find { |tr| tr.text.include?(company.slug) }
    cells = row.css("td").map { |td| td.text.squish }
    [cells[3], cells[4].delete(",").to_f]
  end

  def stat(label)
    Nokogiri::HTML(response.body).xpath("//p[normalize-space()='#{label}']/following-sibling::p").text.squish
  end

  it "counts a distribution company's real invoices less returns, not its orders" do
    company, location, owner = build_company("distribution")
    customer = create(:customer, company: company)
    { "confirmed" => 100_00, "historical" => 250_00, "draft" => 7_00,
      "pending_payment_confirmation" => 9_00, "void" => 11_00 }.each do |status, cents|
      CustomerInvoice.create!(company: company, customer: customer, user: owner, location: location,
        invoice_date: Date.current, status: status).update_columns(total_cents: cents)
    end
    { "confirmed" => 30_00, "historical" => 20_00, "draft" => 5_00 }.each do |status, cents|
      CreditNote.create!(company: company, customer: customer, user: owner, location: location,
        credit_note_date: Date.current, status: status).update_columns(total_cents: cents)
    end
    order(owner, location, "completed", 999_00)
    Current.reset

    expect(listed(company)).to eq(["2", 300.0])

    get super_admin_company_path(company)
    expect(stat("Invoices")).to eq("2")
    expect(stat("Revenue")).to include("300")
  end

  it "counts a restaurant's orders once each, without drafts and voided orders" do
    company, location, owner = build_company("restaurant")
    order(owner, location, "completed", 100_00)
    order(owner, location, "submitted", 50_00)
    order(owner, location, "draft", 7_00)
    order(owner, location, "cancelled", 9_00)
    Current.reset

    expect(listed(company)).to eq(["2", 150.0])

    get super_admin_company_path(company)
    expect(stat("Orders")).to eq("2")
    expect(stat("Revenue")).to include("150")
  end

  it "shows zeros for a company with no branches or sales" do
    company = create(:company, business_type: "distribution")
    Current.reset

    expect(listed(company)).to eq(["0", 0.0])
  end
end
