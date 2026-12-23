# frozen_string_literal: true

require "rails_helper"

# The export hands over every customer's contact details, so it follows the
# owner role itself, not a permission someone could be granted.
RSpec.describe "Admin customers CSV export access", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }

  before do
    Current.company = company
    create(:customer, company: company, name: "Private Person", email: nil, phone: "01011111111")
  end

  it "lets the owner export and shows the button" do
    sign_in create(:user, :owner, company: company)

    get admin_customers_path
    expect(response.body).to include(I18n.t("actions.export_csv"))

    get admin_customers_path(format: :csv)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("01011111111")
  end

  %w[super_manager manager].each do |role|
    it "refuses a #{role}, who still sees the list without the button" do
      sign_in create(:user, company: company, role: role)

      get admin_customers_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Private Person")
      expect(response.body).not_to include(I18n.t("actions.export_csv"))

      [{ params: { format: "csv" } }, { headers: { "Accept" => "text/csv" } }].each do |request_options|
        get admin_customers_path, **request_options
        expect(response).to redirect_to(admin_customers_path)
        expect(flash[:alert]).to eq(I18n.t("flash.unauthorized"))
        expect(response.body).not_to include("01011111111")
      end
    end
  end

  it "refuses even a user holding every permission" do
    user = create(:user, company: company, role: "manager")
    allow_any_instance_of(User).to receive(:can?).and_return(true)
    sign_in user

    get admin_customers_path(format: :csv)

    expect(response).to redirect_to(admin_customers_path)
    expect(response.body).not_to include("01011111111")
  end
end
