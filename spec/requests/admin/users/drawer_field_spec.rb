# frozen_string_literal: true

require "rails_helper"

# The staff form's cash-drawer field: required for restaurants, optional for
# distribution (see User#cash_drawer_required?).
RSpec.describe "Admin::Users drawer field", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:owner) { create(:user, :owner, company: company) }

  before do
    Current.company = company
    sign_in owner
  end

  def select_tag(body)
    body[/<select[^>]*name="user\[assigned_treasury_id\]"[^>]*>.*?<\/select>/m]
  end

  context "in a distribution company" do
    let(:company) { create(:company, business_type: "distribution") }
    let(:staff) { create(:user, company: company, role: "cashier") }

    it "is optional, offers None and keeps a wallet drawer selected" do
      staff.assigned_treasury.update!(treasury_type: "mobile_wallet", name: "Saif wallet")

      get edit_admin_user_path(staff)

      field = select_tag(response.body)
      expect(field).not_to match(/\srequired/)
      expect(field).to include(I18n.t("staff.form.assigned_treasury_blank"))
      expect(field).to match(/selected="selected" value="#{staff.assigned_treasury_id}"|value="#{staff.assigned_treasury_id}" selected/)
      expect(response.body).to include(I18n.t("staff.form.assigned_treasury_optional_hint"))
    end

    it "clears the drawer when None is picked" do
      patch admin_user_path(staff), params: { user: { name: staff.name, assigned_treasury_id: "" } }

      expect(staff.reload.assigned_treasury_id).to be_nil
    end
  end

  context "in a restaurant" do
    let(:company) { create(:company, business_type: "restaurant") }
    let(:staff) { create(:user, company: company, role: "cashier") }

    it "stays required" do
      get edit_admin_user_path(staff)

      expect(select_tag(response.body)).to match(/\srequired/)
    end

    it "keeps the drawer when the field comes back blank" do
      drawer_id = staff.assigned_treasury_id
      patch admin_user_path(staff), params: { user: { name: staff.name, assigned_treasury_id: "" } }

      expect(staff.reload.assigned_treasury_id).to eq(drawer_id)
    end
  end
end
