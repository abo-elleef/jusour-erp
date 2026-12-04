# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin menu item kitchen details", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }
  let!(:offer) { create(:menu_item, company: company, name: "2 Bites", description: "Beef sandwich, coleslaw and a cola") }

  before { sign_in owner }

  it "shows the field with a copy-from-description button" do
    get admin_menu_item_path(offer), headers: { "Turbo-Frame" => Admin::MenuItemsController::TAB_FRAME }
    doc = Nokogiri::HTML(response.body)

    expect(doc.at_css("input[name='menu_item[kitchen_details]'][data-copy-field-target='destination']")).to be_present
    expect(doc.at_css("textarea[name='menu_item[description]'][data-copy-field-target='source']")).to be_present
    expect(doc.at_css("button[data-action='copy-field#copy']")).to be_present
  end

  it "saves the kitchen details" do
    patch admin_menu_item_path(offer), params: { menu_item: { kitchen_details: "1 beef sandwich + coleslaw + V cola" } }

    expect(offer.reload.kitchen_details).to eq("1 beef sandwich + coleslaw + V cola")
  end
end
