# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin upsell settings", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }

  before do
    Current.company = company
    sign_in owner
  end

  it "shows the defaults on the Upsell page: every channel on, 4 suggestions, Place and Charge" do
    get admin_upsell_rules_path

    card = Nokogiri::HTML(response.body).at("[data-testid='upsell-settings']")
    %w[pos call_center online].each { |c| expect(card.at("[data-testid='upsell-channel-#{c}']")["checked"]).to be_present }
    expect(card.at("[data-testid='upsell-max-4']")["checked"]).to be_present
    expect(card.at("[data-testid='upsell-trigger-both']")["checked"]).to be_present
  end

  it "saves a change in place and keeps values in range" do
    patch admin_upsell_settings_path,
          params: { upsell_settings: { upsell_online_enabled: "0", upsell_max_shown: "9", upsell_pos_trigger: "place" } },
          headers: { "Turbo-Frame" => "upsell_settings" }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('id="upsell_settings"')
    Current.company = company
    settings = UpsellSettings.current
    expect(settings.enabled?(:online)).to be(false)
    expect(settings.enabled?(:pos)).to be(true)
    expect(settings.max_shown).to eq(4)
    expect(settings.pos_shortcuts).to eq(["place-order"])

    patch admin_upsell_settings_path, params: { upsell_settings: { upsell_pos_trigger: "nonsense", upsell_max_shown: "1" } }
    expect(response).to redirect_to(admin_upsell_rules_path)
    Current.company = company
    expect(UpsellSettings.current).to have_attributes(pos_trigger: "place", max_shown: 1)
  end

  it "turns a channel off for the online menu and the call center" do
    item = create(:menu_item, company: company)
    UpsellRule.create!(company: company, menu_item: item)
    branch = create(:location, company: company)
    LocationMenuItem.create!(location: branch, menu_item: item, available: true)

    payload = ->(channel) { UpsellRule.menu_payload(branch, menu_items: [item], combos: [], channel: channel) }
    expect(payload.call(:online)[:rules].size).to eq(1)

    UpsellSettings.current.update(upsell_online_enabled: "0", upsell_max_shown: "3")
    expect(payload.call(:online)).to include(rules: [], max_shown: 3)
    expect(payload.call(:call_center)[:rules].size).to eq(1)
  end

  it "keeps cashiers out" do
    sign_in create(:user, company: company, role: "cashier")
    patch admin_upsell_settings_path, params: { upsell_settings: { upsell_pos_enabled: "0" } }

    Current.company = company
    expect(UpsellSettings.current.enabled?(:pos)).to be(true)
  end
end
