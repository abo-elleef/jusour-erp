# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Pricing pages", type: :request do
  around do |example|
    original = ENV["SUPPORT_WHATSAPP"]
    ENV["SUPPORT_WHATSAPP"] = "201000000000"
    example.run
  ensure
    ENV["SUPPORT_WHATSAPP"] = original
  end

  let(:browser) { { "User-Agent" => "Mozilla/5.0 (Linux; Android 14) Chrome/130.0 Mobile" } }
  # Not memoized: some examples open several pages.
  def page = Nokogiri::HTML(response.body)

  def text_of(node) = node.text.squish

  %i[ar en].each do |locale|
    it "asks which business it is in #{locale}, and links to both" do
      get pricing_path(locale: locale)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("1,500", "900", distribution_pricing_path, restaurants_pricing_path)
      expect(response.body).not_to match(/translation[_ ]missing|%\{|%%/i)
    end

    LandingPlan::ALL.each do |business, plans|
      it "shows every #{business} package with its month and year in #{locale}" do
        get "/#{business}/pricing", params: { locale: locale }

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to match(/translation[_ ]missing|%\{|%%/i)
        plans.each do |plan|
          shown = text_of(page.at_css("[data-plan='#{plan.key}']"))
          expect(shown).to include(plan.monthly.to_fs(:delimited), plan.yearly.to_fs(:delimited))
        end
      end
    end

    it "links the cost answer of each landing page to its prices in #{locale}" do
      { welcome_path(locale: locale) => pricing_path, distribution_path(locale: locale) => distribution_pricing_path,
        restaurants_path(locale: locale) => restaurants_pricing_path }.each do |path, prices|
        get path

        expect(page.css("dd a").pluck(:href)).to eq([prices])
      end
    end
  end

  it "has the agreed prices" do
    expect(LandingPlan.for("distribution").map { |plan| [plan.monthly, plan.yearly, plan.warehouses, plan.users] })
      .to eq([[1_500, 15_000, 1, 5], [2_900, 29_000, 3, 15], [4_900, 49_000, 6, nil]])
    expect(LandingPlan.for("restaurants").map { |plan| [plan.monthly, plan.yearly] })
      .to eq([[900, 9_000], [1_700, 17_000], [2_500, 25_000]])
    expect(LandingPlan.find("restaurants", "restaurant").monthly_for_branches(3)).to eq(4_420)
  end

  it "shows the setup price, the extra warehouse and the branch example" do
    get distribution_pricing_path
    expect(text_of(page)).to include("6,000", "400")

    get restaurants_pricing_path
    expect(text_of(page)).to include("3,000", "20%", "4,420")
  end

  it "has the same parts in both languages" do
    shape = lambda do |value|
      case value
      when Hash then value.transform_values(&shape)
      when Array then value.map(&shape)
      end
    end
    LandingPlan::ALL.each_key do |business|
      ar, en = %i[ar en].map { |locale| shape.call(I18n.t("landing_pricing.#{business}", locale: locale)) }
      expect(ar).to eq(en)
    end
  end

  it "names the tapped package in the WhatsApp message and keeps the ad" do
    get distribution_pricing_path(utm_source: "facebook"), headers: browser
    get page.at_css("[data-plan='growth'] a[href^='/ask/']")[:href], headers: browser

    expect(CGI.unescape(response.location)).to include("«النمو»")
    expect(LandingCount.sole).to have_attributes(page: "distribution_pricing", source: "facebook", visits: 1, whatsapp_clicks: 1)
  end

  it "ignores a package that does not exist" do
    get landing_whatsapp_path(page: "restaurants_pricing", plan: "growth")

    expect(CGI.unescape(response.location)).to include(I18n.t("landing.whatsapp_messages.restaurants_pricing", locale: :ar))
  end

  it "keeps the visitor on the same page when they change language" do
    get restaurants_pricing_path
    link = page.at_css("header nav a[lang='en']")[:href]

    expect(link).to start_with(restaurants_pricing_path)
  end

  it "drops the WhatsApp buttons when no number is configured" do
    ENV["SUPPORT_WHATSAPP"] = nil
    get restaurants_pricing_path

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("/ask/")
  end
end
