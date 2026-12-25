# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Delivery area discounts", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:branch) { create(:location, company: company) }
  let!(:maadi) { branch.delivery_areas.create!(company: company, name: "Maadi", fee_cents: 3000) }
  let!(:dokki) { branch.delivery_areas.create!(company: company, name: "Dokki", fee_cents: 2000) }
  let!(:giza) { branch.delivery_areas.create!(company: company, name: "Giza", fee_cents: 2500) }
  let(:path) { discounts_admin_location_delivery_areas_path(branch) }

  before do
    Current.company = company
    sign_in create(:user, :manager, company: company)
  end

  it "puts one offer on the ticked areas only" do
    get path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Maadi", "Dokki", "Giza")

    patch path, params: { area_ids: [maadi.id, dokki.id], discount_type: "percentage", discount_value: "50",
                          discount_starts_at: "", discount_ends_at: "" }
    expect(response).to redirect_to(admin_location_delivery_areas_path(branch))
    expect([maadi, dokki, giza].map { |a| a.reload.charged_fee_cents }).to eq([1500, 1000, 2500])

    get admin_location_delivery_areas_path(branch)
    expect(response.body).to include("50%")
  end

  it "reads the period in Cairo time" do
    patch path, params: { area_ids: [maadi.id], discount_type: "fixed_amount", discount_value: "10",
                          discount_starts_at: "2026-12-26T10:00", discount_ends_at: "2026-12-30T22:00" }
    expect(maadi.reload.discount_starts_at).to eq(Time.zone.local(2026, 12, 26, 10))
    get edit_admin_location_delivery_area_path(branch, maadi)
    expect(response.body).to include('value="2026-12-30T22:00"', 'value="10"')
    get path
    expect(response).to have_http_status(:ok)
  end

  it "removes the offer from the ticked areas" do
    [maadi, dokki].each { |a| a.update!(discount_type: "fixed_amount", discount_value: 5) }
    patch path, params: { area_ids: [maadi.id], remove: "1", discount_type: "", discount_value: "" }
    expect([maadi, dokki].map { |a| a.reload.discount? }).to eq([false, true])
  end

  it "saves nothing when the offer is wrong, incomplete or for no area" do
    [{ area_ids: [maadi.id], discount_type: "percentage", discount_value: "150" },
     { area_ids: [maadi.id], discount_type: "", discount_value: "10" },
     { discount_type: "percentage", discount_value: "10" }].each do |params|
      patch path, params: params
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include('role="alert"')
    end
    expect(maadi.reload.discount?).to be(false)
  end

  it "never touches another branch's area" do
    other = create(:location, company: company).delivery_areas.create!(company: company, name: "Elsewhere", fee_cents: 1000)
    patch path, params: { area_ids: [other.id], discount_type: "percentage", discount_value: "10" }
    expect(other.reload.discount?).to be(false)
  end

  it "is closed to staff who can't manage branches" do
    sign_in create(:user, company: company, role: "sub_manager")
    patch path, params: { area_ids: [maadi.id], discount_type: "percentage", discount_value: "10" }
    expect(maadi.reload.discount?).to be(false)
  end

  it "saves an offer from the area's own form" do
    patch admin_location_delivery_area_path(branch, maadi),
          params: { delivery_area: { discount_type: "fixed_amount", discount_value: "12.5" } }
    expect(maadi.reload.charged_fee_cents).to eq(1750)
  end
end
