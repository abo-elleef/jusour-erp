# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Delivery time settings", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:branch) { create(:location, company: company) }
  let!(:maadi) { branch.delivery_areas.create!(company: company, name: "Maadi") }
  let!(:dokki) { branch.delivery_areas.create!(company: company, name: "Dokki", delivery_minutes: 20) }

  before { Current.company = company }

  describe "all areas on one screen" do
    let(:path) { times_admin_location_delivery_areas_path(branch) }

    it "saves every area at once, blank clearing the time" do
      sign_in create(:user, :manager, company: company)
      get path
      expect(response.body).to include("Maadi", "Dokki")

      patch path, params: { minutes: { maadi.id => "15", dokki.id => "" } }

      expect(response).to redirect_to(admin_location_delivery_areas_path(branch))
      expect([maadi, dokki].map { |a| a.reload.delivery_minutes }).to eq([15, nil])
    end

    it "saves nothing when one is wrong, and never touches another branch's area" do
      sign_in create(:user, :manager, company: company)
      other = create(:location, company: company).delivery_areas.create!(company: company, name: "Elsewhere")

      patch path, params: { minutes: { maadi.id => "15", dokki.id => "soon", other.id => "5" } }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(CGI.unescapeHTML(response.body)).to include(I18n.t("admin.prep_time.errors.minutes", min: 0, max: 600, locale: I18n.default_locale))
      expect(maadi.reload.delivery_minutes).to be_nil

      patch path, params: { minutes: { other.id => "5" } }
      expect(other.reload.delivery_minutes).to be_nil
    end

    it "is closed to staff who can't manage branches" do
      sign_in create(:user, company: company, role: "sub_manager")
      patch path, params: { minutes: { maadi.id => "15" } }
      expect(maadi.reload.delivery_minutes).to be_nil
    end
  end

  describe "company preparation time" do
    before { sign_in create(:user, :owner, company: company) }

    it "saves a range, refuses half of one, and clears" do
      patch admin_settings_path, params: { online_prep_min_minutes: "٣٠", online_prep_max_minutes: "45" }
      expect(company.reload.company_setting.online_prep_minutes).to eq([30, 45])

      patch admin_settings_path, params: { online_prep_min_minutes: "30", online_prep_max_minutes: "" }
      expect(flash[:alert]).to be_present
      expect(company.reload.company_setting.online_prep_minutes).to eq([30, 45])

      patch admin_settings_path, params: { online_prep_min_minutes: "", online_prep_max_minutes: "" }
      expect(company.reload.company_setting.online_prep_minutes).to be_nil

      get admin_settings_path
      expect(response.body).to include("settings-prep-time")
    end

    it "lets a branch set its own" do
      patch admin_location_path(branch), params: { location: { online_prep_min_minutes: "20", online_prep_max_minutes: "25" } }
      expect(branch.reload.online_prep_minutes).to eq([20, 25])
      get edit_admin_location_path(branch)
      expect(response.body).to include("location_online_prep_min_minutes")
    end
  end
end
