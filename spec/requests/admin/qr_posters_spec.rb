# frozen_string_literal: true

require "rails_helper"

# The QR code poster of a branch's public menu and of the storefront website:
# one A4 poster, or two A5 copies on one A4 sheet.
RSpec.describe "Admin QR code posters", type: :request do
  include Devise::Test::IntegrationHelpers

  before { Current.company = company }

  def page = Nokogiri::HTML(response.body)
  def posters = page.css("[data-testid='qr-poster']")
  def scan_urls = page.css("[data-scan-url]").pluck("data-scan-url")

  describe "a branch's public menu" do
    let(:company) { create(:company, name: "Saqr Grill") }
    let(:branch) { create(:location, company: company, name: "Maadi", public_menu_enabled: true) }
    let(:menu_url) { public_menu_url(company_slug: company.slug, location_slug: branch.slug, src: "qr") }

    before { sign_in create(:user, :owner, company: company) }

    it "prints one A4 poster whose code opens the menu, counted as a QR visit" do
      get qr_code_admin_location_path(branch, size: "a4")

      expect(response).to have_http_status(:ok)
      expect(posters.size).to eq(1)
      expect(scan_urls).to eq([menu_url])
      expect(response.body).to include("size: A4 portrait")
      expect(posters.text).to include("Saqr Grill", "امسح الكود لمشاهدة المنيو", "Scan to view our menu")
      expect(page.at_css("[data-controller='auto-print']")).to be_present

      get scan_urls.first
      expect(response).to have_http_status(:ok)
    end

    it "uses the restaurant's own domain once connected, and so does the menu link" do
      company.update!(menu_domain: "www.saqr-grill.com")

      get qr_code_admin_location_path(branch)
      expect(scan_urls).to eq(["https://www.saqr-grill.com/#{branch.slug}?src=qr"])

      get admin_location_path(branch)
      expect(page.at_css("a[href='https://www.saqr-grill.com/#{branch.slug}']")).to be_present
    end

    it "prints the A5 poster twice on one landscape A4 sheet" do
      get qr_code_admin_location_path(branch, size: "a5")

      expect(posters.size).to eq(2)
      expect(scan_urls).to eq([menu_url, menu_url])
      expect(response.body).to include("size: A4 landscape")
    end

    it "falls back to A4 for an unknown size" do
      get qr_code_admin_location_path(branch, size: "a3")
      expect(posters.size).to eq(1)
    end

    it "names the branch only when the company has several public menus" do
      get qr_code_admin_location_path(branch)
      expect(posters.at_css(".poster-subtitle")).to be_nil

      create(:location, company: company, name: "Zamalek", public_menu_enabled: true)
      get qr_code_admin_location_path(branch)
      expect(posters.at_css(".poster-subtitle").text).to eq("Maadi")
    end

    it "offers the code on the branch page only while the menu is public" do
      get admin_location_path(branch)
      expect(page.at_css("[data-testid='qr-a4']")["href"]).to include(qr_code_admin_location_path(branch), "size=a4")
      expect(page.at_css("[data-testid='qr-a5']")["href"]).to include("size=a5")

      branch.update!(public_menu_enabled: false)
      get admin_location_path(branch)
      expect(page.at_css("[data-testid='qr-buttons']")).to be_nil
      get qr_code_admin_location_path(branch)
      expect(response).to have_http_status(:not_found)
    end

    it "is not reachable for another company's branch" do
      other = create(:company)
      foreign = create(:location, company: other, public_menu_enabled: true)
      get qr_code_admin_location_path(foreign)
      expect(response).to have_http_status(:not_found)
    end

    it "is closed to cashiers" do
      sign_in create(:user, company: company)
      get qr_code_admin_location_path(branch)
      expect(response).to redirect_to(pos_path)
    end
  end

  describe "the storefront website" do
    let(:company) { create(:company, business_type: "distribution", name: "Curelix") }
    let!(:storefront) { Storefront.create!(company: company, enabled: true) }

    before { sign_in create(:user, :owner, company: company) }

    it "points at the path address, then the subdomain, then the company's own domain" do
      get qr_code_admin_sales_storefront_path(size: "a5")
      expect(scan_urls).to eq([public_storefront_home_url(company_slug: company.slug, src: "qr")] * 2)
      expect(posters.text).to include("Curelix", "امسح الكود لزيارة موقعنا", "Scan to visit our website")

      allow(Storefront).to receive(:base_domain).and_return("jusour-erp.com")
      storefront.update!(subdomain: "curelix")
      get qr_code_admin_sales_storefront_path
      expect(scan_urls.first).to match(%r{\Ahttps?://curelix\.jusour-erp\.com(:\d+)?/\?src=qr\z})

      storefront.update!(custom_domain: "www.curelix-pharma.com")
      get qr_code_admin_sales_storefront_path
      expect(scan_urls).to eq(["https://www.curelix-pharma.com/?src=qr"])
    end

    it "is offered only while the website is on" do
      get admin_sales_storefront_path
      expect(page.at_css("[data-testid='qr-a5']")["href"]).to include(qr_code_admin_sales_storefront_path, "size=a5")

      storefront.update!(enabled: false)
      get admin_sales_storefront_path
      expect(page.at_css("[data-testid='qr-buttons']")).to be_nil
      get qr_code_admin_sales_storefront_path
      expect(response).to have_http_status(:not_found)
    end
  end
end
