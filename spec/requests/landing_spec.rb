# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Landing page", type: :request do
  include Devise::Test::IntegrationHelpers

  around do |example|
    original = ENV["SUPPORT_WHATSAPP"]
    ENV["SUPPORT_WHATSAPP"] = "201000000000"
    example.run
  ensure
    ENV["SUPPORT_WHATSAPP"] = original
  end

  # A browser's user agent: crawlers and blank agents are not counted.
  let(:browser) { { "User-Agent" => "Mozilla/5.0 (Linux; Android 14) Chrome/130.0 Mobile" } }
  let(:company) { create(:company) }
  let(:owner) do
    Current.company = company
    create(:user, :owner, company: company)
  end

  it "greets a new visitor in Arabic, with WhatsApp and sign-in" do
    get root_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('dir="rtl"', I18n.t("landing.hero_title", locale: :ar))
    expect(response.body).to include(new_user_session_path)
    expect(response.body).to include(landing_whatsapp_path(page: "welcome"))
  end

  %i[ar en].each do |locale|
    it "has all its text in #{locale}" do
      get welcome_path(locale: locale)

      expect(response.body).to include(CGI.escapeHTML(I18n.t("landing.hero_title", locale: locale)))
      expect(response.body).not_to match(/translation[_ ]missing/i)
    end
  end

  it "names its clients, and every logo it uses exists" do
    get root_path

    HomeController::CLIENTS.each do |client|
      expect(response.body).to include(client.name)
      expect(Rails.public_path.join("clients", client.logo)).to exist
    end
  end

  it "keeps the visitor's language on the next visit" do
    get welcome_path(locale: :en)
    get root_path

    expect(response.body).to include('dir="ltr"')
  end

  it "drops the WhatsApp buttons when no number is configured" do
    ENV["SUPPORT_WHATSAPP"] = nil
    get root_path

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("/ask/")

    get landing_whatsapp_path(page: "distribution")
    expect(response).to redirect_to(distribution_path)
  end

  it "sends signed-in staff to their own area" do
    sign_in owner
    get root_path

    expect(response).to redirect_to(admin_root_path)
  end

  it "leads staff back to sign-in after they sign out" do
    post user_session_path, params: { user: { email: owner.email, password: owner.password } }
    delete destroy_user_session_path
    get root_path

    expect(response).to redirect_to(new_user_session_path)
  end

  it "stays reachable at /welcome on a staff device" do
    sign_in owner
    get root_path
    get welcome_path

    expect(response).to have_http_status(:ok)
  end

  { "distribution" => :bazzar, "restaurants" => :saqr }.each do |page, client_key|
    describe "the #{page} page" do
      let(:path) { "/#{page}" }
      let(:scope) { "landing_#{page}" }

      %i[ar en].each do |locale|
        it "has all its text in #{locale}" do
          get path, params: { locale: locale }

          expect(response).to have_http_status(:ok)
          expect(response.body).to include(CGI.escapeHTML(I18n.t("#{scope}.hero_title", locale: locale)))
          expect(response.body).to include("<title>#{I18n.t("brand.name", locale: locale)} — #{I18n.t("#{scope}.title", locale: locale)}</title>")
          expect(response.body).not_to match(/translation[_ ]missing/i)
        end

        it "adds up its sample figures in #{locale}" do
          number = ->(text) { text.gsub(/[^\d−]/, "").tr("−", "-").to_i }
          text = I18n.t(scope, locale: locale)
          panels = [text[:hero_panel], *text[:answers].pluck(:panel)].select { |panel| panel[:total] }

          expect(panels.size).to eq(2)
          panels.each do |panel|
            expect(panel[:rows].sum { |row| number.call(row[:value]) }).to eq(number.call(panel[:total][:value]))
          end
        end
      end

      it "shows only its own client" do
        get path

        shown = HomeController::CLIENTS.select { |client| response.body.include?(client.logo) }
        expect(shown.map(&:key)).to eq([client_key])
      end

      it "has the same parts in both languages" do
        shape = lambda do |value|
          case value
          when Hash then value.transform_values(&shape)
          when Array then value.map(&shape)
          end
        end
        ar, en = %i[ar en].map { |locale| shape.call(I18n.t(scope, locale: locale)) }

        expect(ar).to eq(en)
      end

      it "counts its WhatsApp taps and opens its own message" do
        get landing_whatsapp_path(page: page), headers: browser

        expect(CGI.unescape(response.location)).to include(I18n.t("landing.whatsapp_messages.#{page}", locale: :ar))
        expect(LandingCount.sole).to have_attributes(page: page, whatsapp_clicks: 1)
      end
    end
  end

  describe "counting" do
    let(:ad) { { utm_source: "Facebook", utm_campaign: "Dental Jan" } }
    let(:row) { LandingCount.find_by!(page: "distribution", source: "facebook/dental-jan") }

    it "credits opens and WhatsApp taps to the ad, and opens the page's own message" do
      2.times { get distribution_path(ad), headers: browser }
      link = Nokogiri::HTML(response.body).at_css("a[href^='/ask/']")[:href]
      get link, headers: browser

      # %20, not "+": some phones show the plus signs in the message.
      expect(response.location).to match(%r{\Ahttps://wa\.me/201000000000\?text=[^+]*%20[^+]*\z})
      expect(CGI.unescape(response.location)).to include(I18n.t("landing.whatsapp_messages.distribution", locale: :ar))
      expect(row).to have_attributes(visits: 2, whatsapp_clicks: 1, counted_on: LandingCount.today)
    end

    it "keeps the ad when the visitor changes language" do
      get distribution_path(ad), headers: browser
      get Nokogiri::HTML(response.body).at_css("header nav a[lang]")[:href], headers: browser

      expect(response.body).to include('dir="ltr"')
      expect(row.visits).to eq(2)
    end

    it "counts neither crawlers, link previews, prefetches nor staff" do
      get distribution_path, headers: { "User-Agent" => "facebookexternalhit/1.1" }
      get distribution_path, headers: { "User-Agent" => "" }
      get distribution_path, headers: browser.merge("X-Sec-Purpose" => "prefetch")
      sign_in owner
      get distribution_path, headers: browser

      expect(LandingCount.count).to eq(0)
    end

    it "adds invented sources together past the daily limit" do
      stub_const("LandingCount::MAX_SOURCES_PER_DAY", 1)
      %w[a b c].each { |source| get distribution_path(utm_source: source), headers: browser }

      expect(LandingCount.pluck(:source, :visits)).to contain_exactly(["a", 1], ["other", 2])
    end

    it "still shows the page when counting fails" do
      allow(LandingCount).to receive(:upsert).and_raise(ActiveRecord::StatementInvalid)
      get distribution_path, headers: browser

      expect(response).to have_http_status(:ok)
    end

    it "ignores odd parameters" do
      get distribution_path(utm_source: { a: 1 }), headers: browser

      expect(response).to have_http_status(:ok)
      expect(LandingCount.sole.source).to eq("direct")
    end
  end

  it "shows the super admin which ad brings WhatsApp taps" do
    LandingCount.create!(page: "distribution", source: "facebook/jan", counted_on: LandingCount.today, visits: 40, whatsapp_clicks: 3)
    LandingCount.create!(page: "distribution", source: "facebook/old", counted_on: LandingCount.today - 60, visits: 9)
    get super_admin_landing_counts_path
    expect(response).to have_http_status(:redirect)

    sign_in SuperAdminUser.create!(name: "Root", email: "root@example.com", password: "password123",
                                   password_confirmation: "password123"), scope: :super_admin_user
    get super_admin_landing_counts_path

    expect(response.body).to include("facebook/jan", "7.5")
    expect(response.body).not_to include("facebook/old")
  end
end
