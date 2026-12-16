# frozen_string_literal: true

require "rails_helper"

# Delete = out of the lists, restorable (customers:delete). Delete permanently =
# the row is gone, only for a deleted customer nothing points at (customers:destroy).
RSpec.describe "Admin customer delete", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:customer) { create(:customer, company: company) }

  before do
    Current.company = company
    sign_in owner
  end

  def staff_with(*permissions)
    role = Role.create!(company: company, name: "Desk", key: "desk", permissions: %w[dashboard:view customers:manage] + permissions)
    create(:user, company: company, role: "custom", role_id: role.id)
  end

  def open_balance!(cents)
    treasury = Treasury.new(company: company, balance_cents: cents)
    allow_any_instance_of(Customer).to receive(:ar_treasury).and_return(treasury)
  end

  describe "delete" do
    it "keeps the customer and their orders, records who did it and leaves the list" do
      order = create(:order, company: company, customer: customer)
      order.update_columns(status: "completed")

      delete admin_customer_path(customer)

      expect(response).to redirect_to(admin_customers_path)
      expect(customer.reload).to be_deleted
      expect(customer.deleted_by).to eq(owner)
      expect(order.reload.customer).to eq(customer)
      expect(customer.customer_activities.pluck(:activity_type)).to eq(["customer_deleted"])

      get admin_customers_path
      expect(response.body).not_to include(admin_customer_path(customer))
      get admin_customers_path(deleted: 1)
      expect(response.body).to include(admin_customer_path(customer))
      get admin_customer_path(customer)
      expect(response.body).to include("customer-deleted-badge")
    end

    it "refuses while the account balance is not zero" do
      open_balance!(5_000)
      delete admin_customer_path(customer)

      expect(flash[:alert]).to include(I18n.t("customers.deletion.blocked.balance"))
      expect(customer.reload).not_to be_deleted
    end

    it "refuses while an order is open" do
      create(:order, company: company, customer: customer).update_columns(status: "submitted")
      delete admin_customer_path(customer)

      expect(flash[:alert]).to include(I18n.t("customers.deletion.blocked.open_orders"))
      expect(customer.reload).not_to be_deleted
    end
  end

  describe "restore" do
    before { customer.soft_delete(by: owner) }

    it "brings the customer back" do
      post restore_admin_customer_path(customer)

      expect(customer.reload).not_to be_deleted
      expect(customer.deleted_by).to be_nil
      expect(customer.customer_activities.pluck(:activity_type)).to contain_exactly("customer_deleted", "customer_restored")
    end

    it "happens by itself when they order again" do
      create(:order, company: company, customer: Customer.find(customer.id))
      expect(customer.reload).not_to be_deleted
    end
  end

  describe "delete permanently" do
    it "needs the customer deleted first" do
      delete destroy_permanently_admin_customer_path(customer)

      expect(flash[:alert]).to include(I18n.t("customers.deletion.blocked.not_deleted"))
      expect(Customer.exists?(customer.id)).to be(true)
    end

    it "removes a customer who only sent an online request, keeping the request" do
      branch = online_branch(company)
      item = create(:menu_item, company: company, base_price_cents: 5_000)
      create(:location_menu_item, location: branch, menu_item: item, available: true)
      request = OnlineOrders::SubmitService.call(location: branch, params: online_params(item: item)).request
      request.update_columns(customer_id: customer.id)
      lead = create(:lead, company: company, created_by: owner, customer: customer)
      customer.soft_delete(by: owner)

      delete destroy_permanently_admin_customer_path(customer)

      expect(response).to redirect_to(admin_customers_path(deleted: 1))
      expect(Customer.exists?(customer.id)).to be(false)
      expect(request.reload.customer_id).to be_nil
      expect(lead.reload.customer_id).to be_nil
    end

    it "refuses a customer with orders" do
      create(:order, company: company, customer: customer).update_columns(status: "completed")
      customer.soft_delete(by: owner)
      delete destroy_permanently_admin_customer_path(customer)

      expect(flash[:alert]).to include(I18n.t("customers.deletion.blocked.orders"))
      expect(Customer.exists?(customer.id)).to be(true)
    end

    it "refuses a customer with a credit note and undoes everything it had started" do
      CreditNote.create!(customer: customer, location: create(:location, company: company), user: owner,
        company: company, credit_note_date: Date.current, status: "draft")
      customer.addresses.create!(address: "12 Nile St")
      customer.soft_delete(by: owner)

      delete destroy_permanently_admin_customer_path(customer)

      expect(response).to redirect_to(admin_customer_path(customer))
      expect(flash[:alert]).to start_with(I18n.t("flash.customer.cannot_delete", reasons: "").delete_suffix("."))
      expect(Customer.exists?(customer.id)).to be(true)
      expect(customer.reload.addresses.count).to eq(1)
      expect(customer.customer_activities.count).to eq(1)
    end
  end

  describe "who may" do
    it "lets customers:delete delete and restore, not delete permanently" do
      sign_in staff_with("customers:delete")
      delete admin_customer_path(customer)
      expect(customer.reload).to be_deleted

      delete destroy_permanently_admin_customer_path(customer)
      expect(Customer.exists?(customer.id)).to be(true)

      post restore_admin_customer_path(customer)
      expect(customer.reload).not_to be_deleted
    end

    it "lets customers:destroy delete permanently" do
      customer.soft_delete(by: owner)
      sign_in staff_with("customers:destroy")
      delete destroy_permanently_admin_customer_path(customer)
      expect(Customer.exists?(customer.id)).to be(false)
    end

    it "refuses both without the permissions, and hides the Deleted tab" do
      sign_in staff_with
      delete admin_customer_path(customer)
      expect(customer.reload).not_to be_deleted

      customer.soft_delete(by: owner)
      get admin_customers_path(deleted: 1)
      expect(response.body).not_to include("customers-tabs")
      expect(response.body).not_to include(admin_customer_path(customer))
    end

    it "gives both to the owner role only by default" do
      holders = Permission::BUILTIN_ROLES.select { |_, r| (r[:permissions] & %w[customers:delete customers:destroy]).any? }
      expect(holders.keys).to eq(["owner"])
    end
  end

  describe "pickers" do
    before { customer.update_columns(name: "Zaki Deleted", phone: "01012345678") }

    it "leaves a deleted customer out of name searches but finds them by full phone" do
      customer.soft_delete(by: owner)

      expect(Accounting::PartyOptions.search_customers("Zaki")).to be_empty
      get customers_search_path(q: "Zaki", format: :json)
      expect(response.parsed_body["results"]).to be_empty
      get customers_search_path(q: "01012345678", format: :json)
      expect(response.parsed_body.dig("exact", "id")).to eq(customer.id)
    end
  end
end
