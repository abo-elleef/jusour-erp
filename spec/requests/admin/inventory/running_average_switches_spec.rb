# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Running average switch page", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company) }
  let!(:beef) do
    create(:ingredient, company: company, name: "Beef", cost_per_unit_cents: 200)
      .tap { |ing| ing.update_columns(average_cost_cents: 900) }
  end

  before { sign_in owner }

  it "previews the change with the switch off" do
    get admin_inventory_running_average_switch_path(locale: "en")

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Beef")
    expect(response.body).to include("+350%")
    expect(response.body).to include('data-testid="average-switch-on"')
  end

  it "filters to costs far off" do
    get admin_inventory_running_average_switch_path(filter: "recipes")

    expect(response.body).not_to include('data-testid="average-switch-ingredient"')
  end

  it "switches on and off" do
    post admin_inventory_running_average_switch_path

    expect(response).to redirect_to(admin_inventory_running_average_switch_path)
    expect(beef.reload.cost_per_unit_cents.to_d).to eq(900)
    expect(company.reload.ingredient_cost_from_average?).to be(true)

    delete admin_inventory_running_average_switch_path

    expect(company.reload.ingredient_cost_from_average?).to be(false)
    expect(beef.reload.cost_per_unit_cents.to_d).to eq(900)
  end

  it "does not let a user without inventory settings switch" do
    viewer = create(:user, :manager, company: company)
    allow_any_instance_of(User).to receive(:can?).and_call_original
    allow_any_instance_of(User).to receive(:can?).with("inventory:edit_costs").and_return(false)
    sign_in viewer

    post admin_inventory_running_average_switch_path

    expect(company.reload.ingredient_cost_from_average?).to be(false)
  end
end
