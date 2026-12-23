# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin dashboard Create new links", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, feature_overrides: { "ar_credit_sales" => true }) }
  let(:sale) { new_admin_sales_customer_invoice_path }
  let(:payment) { new_admin_accounting_voucher_path(direction: "payment") }
  let(:receipt) { new_admin_accounting_voucher_path(direction: "receipt") }

  before { Current.company = company }

  # The create links on the dashboard for this user, and that each one opens.
  def links_for(user)
    sign_in user
    get admin_root_path
    expect(response).to have_http_status(:ok)
    links = Nokogiri::HTML(response.body).css("[data-testid=dashboard-create-links] a").pluck("href")
    links.each do |path|
      get path
      expect(response).to have_http_status(:ok), "#{path} did not open"
    end
    links
  end

  def allow_only(*permissions)
    allow_any_instance_of(User).to receive(:can?) { |_, permission| permissions.include?(permission.to_s) }
  end

  it "offers a sale, a payment voucher and a receipt voucher to the owner" do
    expect(links_for(create(:user, :owner, company: company))).to eq([sale, payment, receipt])
  end

  it "has no sale when the company does not sell on invoices" do
    company.update!(feature_overrides: { "ar_credit_sales" => false })

    expect(links_for(create(:user, :owner, company: company))).to eq([payment, receipt])
  end

  it "has no vouchers without accounting:transactions" do
    user = create(:user, :owner, company: company)
    allow_only("customers:manage")

    expect(links_for(user)).to eq([sale])
  end

  it "has no section for someone who may create none of them" do
    user = create(:user, :owner, company: company)
    allow_only

    expect(links_for(user)).to be_empty
    expect(response.body).not_to include("dashboard-create-links")
  end
end
