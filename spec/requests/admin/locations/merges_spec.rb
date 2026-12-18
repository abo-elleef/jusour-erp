# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin location merge screen", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let!(:source) { create(:location, company: company, name: "Old branch", active: false) }
  let!(:target) { create(:location, company: company, name: "New branch") }

  before { Current.company = company }

  it "shows what the stock becomes, then moves and deletes" do
    sign_in owner
    ingredient = create(:ingredient, company: company, name: "Flour", quantity_on_hand: 0)
    create(:ingredient_location, ingredient: ingredient, location: source, quantity_on_hand: -3)

    get new_admin_location_merge_path(source)
    expect(response.body).to include("New branch", "merge-counts")
    expect(response.body).not_to include("merge-stock")

    get new_admin_location_merge_path(source, target_id: target.id)
    expect(response.body).to include("merge-stock", "Flour")

    post admin_location_merge_path(source), params: { target_id: target.id }
    expect(response).to redirect_to(admin_location_path(target))
    expect(Location.exists?(source.id)).to be false
  end

  it "asks for a target when none was chosen" do
    sign_in owner
    post admin_location_merge_path(source)

    expect(response).to redirect_to(new_admin_location_merge_path(source))
    expect(flash[:alert]).to eq(I18n.t("admin.locations.merge.refused.target_required"))
  end

  it "is for owners only" do
    sign_in create(:user, :manager, company: company)
    post admin_location_merge_path(source), params: { target_id: target.id }

    expect(Location.exists?(source.id)).to be true
  end
end
