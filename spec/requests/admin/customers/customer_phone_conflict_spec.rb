# frozen_string_literal: true

require "rails_helper"

# A rep who types a phone another customer already has learns whose customer it
# is: the name links to that customer, and the rep it is assigned to now is named.
RSpec.describe "Customer form: phone already on another customer", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:rep) { create(:user, company: company, name: "Sara Rep") }

  before do
    Current.company = company
    sign_in owner
  end

  def error_box
    Nokogiri::HTML(response.body).at("[data-testid=customer-errors]")
  end

  it "names the customer as a link and its current rep" do
    existing = create(:customer, name: "Al Shifa Clinic", phone: "01033333333", assigned_user: rep)

    expect {
      post admin_customers_path, params: { customer: { name: "Al Shifa", phone: "٠١٠ ٣٣٣٣ ٣٣٣٣" } }
    }.not_to change(Customer, :count)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(error_box.text).to include(I18n.t("phones.errors.assigned_to", name: "Sara Rep"))
    expect(error_box.at("a").text).to eq("Al Shifa Clinic")
    expect(error_box.at("a")["href"]).to eq(admin_customer_path(existing))
  end

  it "says the customer is unassigned when nobody has it" do
    create(:customer, name: "Al Shifa Clinic", phone: "01033333333", phone_secondary: "01044444444")
    mine = create(:customer, name: "Mine", phone: "01055555555")

    patch admin_customer_path(mine), params: { customer: { phone_secondary: "01044444444" } }

    expect(response).to have_http_status(:unprocessable_entity)
    expect(error_box.text).to include("Al Shifa Clinic", I18n.t("phones.errors.unassigned"))
  end

  it "never matches another company's customer" do
    other = create(:company)
    Current.company = other
    create(:customer, company: other, name: "Elsewhere", phone: "01033333333")
    Current.company = company

    post admin_customers_path, params: { customer: { name: "Al Shifa", phone: "01033333333" } }

    expect(response).to have_http_status(:redirect)
  end
end
