# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin customer delete", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:customer) { create(:customer, company: company) }

  before do
    Current.company = company
    sign_in owner
  end

  it "deletes a customer who only sent an online request, keeping the request" do
    branch = online_branch(company)
    item = create(:menu_item, company: company, base_price_cents: 5_000)
    create(:location_menu_item, location: branch, menu_item: item, available: true)
    request = OnlineOrders::SubmitService.call(location: branch, params: online_params(item: item)).request
    request.update_columns(customer_id: customer.id)
    lead = create(:lead, company: company, created_by: owner, customer: customer)

    delete admin_customer_path(customer)

    expect(response).to redirect_to(admin_customers_path)
    expect(Customer.exists?(customer.id)).to be(false)
    expect(request.reload.customer_id).to be_nil
    expect(lead.reload.customer_id).to be_nil
  end

  it "refuses a customer with a credit note and says why instead of claiming success" do
    CreditNote.create!(customer: customer, location: create(:location, company: company), user: owner,
      company: company, credit_note_date: Date.current, status: "draft")

    delete admin_customer_path(customer)

    expect(response).to redirect_to(admin_customer_path(customer))
    expect(flash[:alert]).to start_with(I18n.t("flash.customer.cannot_delete", reasons: "").delete_suffix("."))
    expect(Customer.exists?(customer.id)).to be(true)
  end
end
