# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin customer form and page", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }

  before do
    Current.company = company
    sign_in owner
  end

  def form_at(path)
    get path
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  it "offers the customer types, starting at regular, and saves the credit terms" do
    types = form_at(new_admin_customer_path).css("input[type=radio][name='customer[customer_type]']")
    expect(types.pluck("value")).to eq(Customer::CUSTOMER_TYPES)
    expect(types.select { |r| r["checked"] }.pluck("value")).to eq(["regular"])

    post admin_customers_path, params: { customer: {
      name: "Al Shifa", phone: "01012345678", customer_type: "commercial", discount_override_percent: "7.5",
      credit_warning_limit_pounds: "1000", credit_hard_limit_pounds: "1500.50", credit_terms_days: "30"
    } }
    expect(Customer.unscoped.find_by!(name: "Al Shifa")).to have_attributes(
      customer_type: "commercial", discount_override_percent: 7.5,
      credit_warning_limit_cents: 100_000, credit_hard_limit_cents: 150_050, credit_terms_days: 30
    )
  end

  it "saves a customer whose address row was left empty" do
    address = form_at(new_admin_customer_path).at("textarea[name='customer[addresses_attributes][0][address]']")
    expect(address["required"]).to be_nil

    post admin_customers_path, params: { customer: {
      name: "No Address", phone: "01012345679", addresses_attributes: { "0" => { label: "", address: "", is_default: "0" } }
    } }
    expect(CustomerAddress.where(customer_id: Customer.unscoped.find_by!(name: "No Address").id)).to be_empty
  end

  it "keeps saved values on the edit form, in a shape its number check accepts" do
    customer = create(:customer, name: "Al Shifa", credit_hard_limit_cents: 150_050, discount_override_percent: 7.5)
    customer.addresses.create!(address: "12 Nile St")
    form = form_at(edit_admin_customer_path(customer))

    %w[credit_hard_limit_pounds discount_override_percent].each do |field|
      input = form.at("input[name='customer[#{field}]']")
      expect(input["value"]).to match(/\A#{input['pattern']}\z/)
    end
    expect(form.at("textarea[name='customer[addresses_attributes][0][address]']")["required"]).to be_present
  end

  it "shows who to call and who follows up in the overview tab, not the page header" do
    customer = create(:customer, name: "Al Shifa", phone: "01012345678", assigned_user: owner, next_follow_up_at: Date.current + 3)

    expect(form_at(admin_customer_path(customer)).text).not_to include("01012345678")

    get admin_customer_path(customer), headers: { "Turbo-Frame" => "customer_tab" }
    details = Nokogiri::HTML(response.body).at("[data-testid=customer-contact-details]")
    expect(details.text).to include("01012345678", owner.name)
    expect(details.at("[data-testid=customer-next-follow-up]")).to be_present
    expect(details.at("a[href='#{admin_user_path(owner)}']")["data-turbo-frame"]).to eq("_top")
  end

  it "has no commercial section for a restaurant" do
    company.update!(business_type: "restaurant", feature_overrides: {})
    form = form_at(new_admin_customer_path)
    expect(form.at("[data-testid=customer-types]")).to be_nil
    expect(form.at("input[name='customer[phone]']")).to be_present
  end
end
