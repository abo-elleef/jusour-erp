# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin merged customer links", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:survivor) { create(:customer, company: company, name: "نبيل صادق", legacy_code: "100") }
  let(:duplicate) { create(:customer, company: company, name: "نبيل صادق1", legacy_code: "1106") }

  before do
    Current.company = company
    sign_in owner
    Customers::Merge.new(survivor: survivor, duplicates: [duplicate], by: owner).call
  end

  it "sends an old link to a merged customer to the customer it was merged into" do
    get admin_customer_path(duplicate)

    expect(response).to redirect_to(admin_customer_path(survivor))
  end

  it "leaves merged customers out of the customers list" do
    get admin_customers_path

    expect(response.body).to include("نبيل صادق")
    expect(response.body).not_to include("نبيل صادق1")
  end
end
