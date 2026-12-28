# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Public menus", type: :request do
  include ApplicationHelper

  let(:company) { create(:company, slug: "acme-cafe", name: "Acme Cafe") }
  let!(:branch) do
    create(:location, company: company, name: "Downtown", slug: "downtown", location_type: "branch",
      active: true, public_menu_enabled: true)
  end
  let!(:category) { create(:category, company: company, name: "Mains") }
  let!(:menu_item) do
    create(:menu_item, company: company, category: category, name: "Burger", base_price_cents: 1500, available: true)
  end
  let!(:location_menu_item) do
    create(:location_menu_item, location: branch, menu_item: menu_item, available: true)
  end

  before { Current.company = company }

  describe "link preview tags" do
    def tag(property)
      Nokogiri::HTML(response.body).at_css("meta[property='#{property}'], meta[name='#{property}']")&.[]("content")
    end

    def attach_photo
      menu_item.image.attach(io: Rails.root.join("public/apple-touch-icon.png").open, filename: "burger.png", content_type: "image/png")
    end

    it "describes the branch menu with a full image address" do
      attach_photo

      get public_menu_path(company_slug: company.slug, location_slug: branch.slug)

      expect(tag("og:title")).to eq(I18n.t("public.menu.share_title", company: "Acme Cafe", locale: :ar))
      expect(tag("og:description")).to be_present
      expect(tag("og:image")).to start_with("http://www.example.com/rails/active_storage/representations/")
      expect(tag("twitter:card")).to eq("summary_large_image")
    end

    it "leaves the image out when no dish has a photo" do
      get public_menu_path(company_slug: company.slug, location_slug: branch.slug)

      expect(tag("og:title")).to be_present
      expect(tag("og:image")).to be_nil
      expect(tag("twitter:card")).to be_nil
    end

    it "gives the branch list a photo from the first branch that has one" do
      attach_photo
      create(:location, company: company, name: "Annex", slug: "annex", location_type: "branch",
        active: true, public_menu_enabled: true, position: branch.position)

      get public_menus_path(company_slug: company.slug)

      expect(tag("og:image")).to start_with("http://www.example.com/rails/active_storage/representations/")
    end
  end

  describe "GET /m/:company_slug" do
    it "shows branch picker without login" do
      create(:location, company: company, name: "Uptown", slug: "uptown", location_type: "branch",
        active: true, public_menu_enabled: true)

      get public_menus_path(company_slug: company.slug)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Downtown")
      expect(response.body).to include("Uptown")
    end

    it "excludes branches without public menu enabled" do
      create(:location, company: company, name: "Private Branch", slug: "private", location_type: "branch",
        active: true, public_menu_enabled: false)

      get public_menus_path(company_slug: company.slug)

      expect(response).to redirect_to(public_menu_path(company_slug: company.slug, location_slug: branch.slug))
    end

    it "redirects to the menu when only one branch exists" do
      get public_menus_path(company_slug: company.slug)

      expect(response).to redirect_to(public_menu_path(company_slug: company.slug, location_slug: branch.slug))
    end
  end

  describe "GET /m/:company_slug/:location_slug" do
    it "shows the branch menu without login" do
      branch.update!(whatsapp_number: "+20 10 1234 5678")

      get public_menu_path(company_slug: company.slug, location_slug: branch.slug)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Burger")
      expect(response.body).to include("Downtown")
      expect(response.body).to include(format_money(1500))
      expect(response.body).to include("wa.me/201012345678")
      expect(response.body).to include("+20 10 1234 5678")
    end

    it "returns not found for inactive company" do
      company.update!(active: false)

      get public_menu_path(company_slug: company.slug, location_slug: branch.slug)

      expect(response).to have_http_status(:not_found)
    end

    it "shows the restaurant's branches when this one closed its menu or never existed" do
      other = create(:location, company: company, slug: "uptown", location_type: "branch", active: true, public_menu_enabled: true)
      branch.update!(public_menu_enabled: false)

      %w[downtown gone].each do |slug|
        get public_menu_path(company_slug: company.slug, location_slug: slug, src: "app")
        expect(response).to redirect_to("/m/acme-cafe/?src=app")
        follow_redirect!
        expect(response).to redirect_to(public_menu_path(company_slug: company.slug, location_slug: other.slug, src: "app"))
      end
    end

    it "ends on the branch list when no branch has a public menu" do
      branch.update!(public_menu_enabled: false)

      get public_menu_path(company_slug: company.slug, location_slug: branch.slug)
      follow_redirect!

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("public.menu.no_branches", locale: :en))
    end
  end

  describe "the branch list" do
    include ActiveSupport::Testing::TimeHelpers

    let!(:second) do
      create(:location, company: company, name: "Uptown", slug: "uptown", location_type: "branch", active: true,
        public_menu_enabled: true, address: "9 Hill St", phone: "01000000001", whatsapp_number: "201000000002")
    end

    def t(key, **) = I18n.t("public.#{key}", locale: :ar, **)

    def cards
      get public_menus_path(company_slug: company.slug)
      Nokogiri::HTML(response.body).css("[data-testid='branch-card']").index_by { |card| card.at_css("h2").text }
    end

    it "shows each branch's address and contact buttons beside its menu link" do
      card = cards.fetch("Uptown")

      expect(card.text).to include("9 Hill St", t("menu.view_menu"))
      expect(card.css("a").pluck("href")).to eq([public_menu_path(company_slug: company.slug, location_slug: "uptown"),
        second.phone_url, second.whatsapp_url])
      expect(card.text).not_to include(t("menu.open_now"), t("menu.closed_now"))
    end

    it "says which branches take orders now, their hours and whether they deliver" do
      second.update!(online_ordering_enabled: true)
      branch.update!(online_ordering_enabled: true, online_open_time: "09:00", online_close_time: "17:00")
      second.delivery_areas.create!(name: "Hill", fee_cents: 2000)

      travel_to(Time.find_zone(company.timezone).local(2026, 6, 10, 20, 0)) do
        list = cards
        expect(list.fetch("Uptown").text).to include(t("menu.open_now"), t("menu.order_now"), t("menu.delivery_and_pickup"))
        expect(list.fetch("Downtown").text).to include(t("menu.closed_now"), t("menu.view_menu"), t("online_order.pickup"), "9:00")
      end
    end
  end

  describe "Most popular row" do
    let(:pinned_item) do
      create(:menu_item, company: company, category: category, name: "Chef Pick", base_price_cents: 2000, available: true)
    end

    before do
      create(:location_menu_item, location: branch, menu_item: pinned_item, available: true)
      branch.update!(top_seller_pinned_item_ids: [pinned_item.id])
    end

    def row
      get public_menu_path(company_slug: company.slug, location_slug: branch.slug)
      Nokogiri::HTML(response.body).at("#top-sellers-section")
    end

    it "shows pinned items when the branch turned it on for the online menu" do
      branch.update!(online_top_sellers_enabled: true)
      expect(row.text).to include("Chef Pick")
    end

    it "is left out when only the register has it" do
      branch.update!(pos_top_sellers_enabled: true, online_top_sellers_enabled: false)
      expect(row).to be_nil
    end
  end
end
