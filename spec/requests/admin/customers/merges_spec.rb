# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin customer merge screen", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, feature_overrides: { "ar_credit_sales" => true }) }
  let(:owner) { create(:user, :owner, company: company) }
  let!(:survivor) { create(:customer, company: company, name: "نبيل صادق", legacy_code: "100", phone: "01000000001") }
  let!(:duplicate) { create(:customer, company: company, name: "نبيل  صادق1", legacy_code: "1106", phone: "01000000002") }
  let!(:stranger) { create(:customer, company: company, name: "Mona Adel", legacy_code: "55", phone: "01000000003") }

  before do
    Current.company = company
    sign_in owner
  end

  def give_account(customer)
    treasury = Treasury.unscoped.create!(company: company, name: "AR #{customer.legacy_code}",
                                         treasury_type: "customer_ar", customer_id: customer.id)
    customer.update_columns(treasury_id: treasury.id)
  end

  def role_user(*permissions)
    key = "r#{SecureRandom.hex(3)}"
    role = Role.create!(company: company, name: key, key: key, permissions: permissions)
    create(:user, company: company, role_id: role.id)
  end

  describe "finding the duplicate" do
    it "suggests customers with the same name, ignoring a trailing number and extra spaces" do
      get new_admin_customer_merge_path(survivor)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(new_admin_customer_merge_path(survivor, duplicate_id: duplicate.id))
      expect(response.body).not_to include("Mona Adel")
    end

    it "searches by phone typed in Arabic digits, and by old code" do
      ["٠١٠٠٠٠٠٠٠٠٣", "55", "mona"].each do |query|
        get new_admin_customer_merge_path(survivor, q: query)
        expect(response.body).to include("Mona Adel")
      end
    end

    it "never offers the customer itself, a deleted one, or another company's" do
      stranger.update_columns(deleted_at: Time.current)
      other = create(:company)
      foreign = Customer.unscoped.create!(company: other, name: "Mona Foreign", phone: "01000000009")

      get new_admin_customer_merge_path(survivor, q: "mona")
      expect(response.body).not_to include("Mona Adel")
      expect(response.body).not_to include("Mona Foreign")

      post admin_customer_merge_path(survivor), params: { duplicate_id: foreign.id }
      expect(response).to redirect_to(new_admin_customer_merge_path(survivor))
      expect(Customer.unscoped.find(foreign.id).merged_into_id).to be_nil

      post admin_customer_merge_path(survivor), params: { duplicate_id: survivor.id }
      expect(survivor.reload).not_to be_merged
    end
  end

  it "compares the two, with a link to keep the other one instead" do
    duplicate.update!(email: nil)
    get new_admin_customer_merge_path(survivor, duplicate_id: duplicate.id)

    expect(response.body).to include("merge-comparison", "01000000002")
    expect(response.body).to include(new_admin_customer_merge_path(duplicate, duplicate_id: survivor.id))
    expect(response.body).not_to include("merge-left-over")
  end

  it "merges and opens the kept customer" do
    post admin_customer_merge_path(survivor), params: { duplicate_id: duplicate.id }

    expect(response).to redirect_to(admin_customer_path(survivor))
    retired = Customer.including_merged.find(duplicate.id)
    expect(retired.merged_into).to eq(survivor)
    expect(retired.merged_by).to eq(owner)
    expect(survivor.reload.phone_secondary).to eq("01000000002")
  end

  it "shows phones that do not fit and keeps them in the timeline note" do
    survivor.update!(phone_secondary: "01000000007")

    get new_admin_customer_merge_path(survivor, duplicate_id: duplicate.id)
    expect(response.body).to include("merge-left-over")

    post admin_customer_merge_path(survivor), params: { duplicate_id: duplicate.id }
    note = survivor.customer_activities.find_by(activity_type: "customer_merge").note
    expect(note).to include("01000000002", duplicate.email)
    expect(note).not_to include("01000000007")
  end

  it "refuses two customers with credit accounts, before and on submit" do
    [survivor, duplicate].each { |customer| give_account(customer) }

    get new_admin_customer_merge_path(survivor, duplicate_id: duplicate.id)
    expect(response.body).to include("merge-refusal")
    expect(response.body).not_to include(I18n.t("customers.merge.submit"))

    post admin_customer_merge_path(survivor), params: { duplicate_id: duplicate.id }
    expect(flash[:alert]).to eq(I18n.t("customers.merge.refused.two_accounts"))
    expect(duplicate.reload).not_to be_merged
  end

  describe "who may merge" do
    it "allows a manager with both delete and see-all, and nobody with only one" do
      sign_in role_user("customers:manage", "customers:delete", "sales:see_all")
      get admin_customer_path(survivor)
      expect(response.body).to include(new_admin_customer_merge_path(survivor))

      [%w[customers:manage sales:see_all], %w[customers:manage customers:delete]].each do |permissions|
        sign_in role_user(*permissions)
        post admin_customer_merge_path(survivor), params: { duplicate_id: duplicate.id }
        expect(duplicate.reload).not_to be_merged
        get admin_customers_merged_path
        expect(response).not_to have_http_status(:ok)
      end
    end

    it "is not offered to a restaurant" do
      company.update!(feature_overrides: {})
      get admin_customer_path(survivor)
      expect(response.body).not_to include(new_admin_customer_merge_path(survivor))

      post admin_customer_merge_path(survivor), params: { duplicate_id: duplicate.id }
      expect(duplicate.reload).not_to be_merged
    end
  end

  describe "the Merged tab" do
    before { Customers::Merge.new(survivor: survivor, duplicates: [duplicate], by: owner).call }

    it "is linked from the list and shows each merged customer with the one it became" do
      get admin_customers_path
      expect(response.body).to include(admin_customers_merged_path)

      get admin_customers_merged_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("1106", admin_customer_path(survivor))
    end

    it "searches by either name or code" do
      %w[1106 100].each do |query|
        get admin_customers_merged_path(q: query)
        expect(response.body).to include("1106")
      end
      get admin_customers_merged_path(q: "mona")
      expect(response.body).not_to include("1106")
    end

    it "follows a chain of merges to the customer that is still live" do
      Customers::Merge.new(survivor: stranger, duplicates: [survivor.reload], by: owner).call

      get admin_customers_merged_path(sort: "name", dir: "asc")
      expect(response.body).to include(admin_customer_path(stranger))
      expect(response.body).not_to include(admin_customer_path(survivor))
    end
  end
end
