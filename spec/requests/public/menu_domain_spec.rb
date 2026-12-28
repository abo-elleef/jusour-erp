# frozen_string_literal: true

require "rails_helper"

RSpec.describe "A restaurant's own domain for its public menu", type: :request do
  let(:company) { create(:company, name: "Crispy House", slug: "crispy", menu_domain: "www.crispy-house.com") }
  let!(:branch) { online_branch(company).tap { |location| location.update!(name: "Maadi", slug: "maadi") } }

  before do
    Current.company = company
    host! "www.crispy-house.com"
  end

  def add_branch(name)
    create(:location, company: company, name: name, slug: name.downcase, location_type: "branch", active: true,
      public_menu_enabled: true)
  end

  def page = Nokogiri::HTML(response.body)

  it "shows the only branch's menu on the bare domain itself" do
    get "/?src=qr"

    expect(response).to have_http_status(:ok)
    expect(page.at("[data-controller~='menu-visit']")["data-menu-visit-url-value"]).to eq("/m/crispy/maadi/seen")
  end

  it "shows the menu on the branch's address too, where printed QR codes lead" do
    get "/maadi?src=qr"

    expect(response).to have_http_status(:ok)
    expect(page.at("[data-controller~='menu-visit']")["data-menu-visit-url-value"]).to eq("/m/crispy/maadi/seen")
  end

  it "lists the branches when there are several, each at its short address and back" do
    add_branch("Zamalek")

    get "/"
    expect(response).to have_http_status(:ok)
    expect(page.css("a").pluck("href")).to include("/maadi", "/zamalek")

    get "/zamalek"
    expect(response).to have_http_status(:ok)
    expect(page.css("a").pluck("href")).to include("/")
  end

  it "shows an empty list, not an error or a loop, when no branch is public" do
    branch.update!(public_menu_enabled: false)

    get "/"
    expect(response).to have_http_status(:ok)
  end

  it "goes to the front page for a branch that does not exist, keeping the visit tag" do
    get "/gone?src=qr"
    expect(response).to redirect_to("http://www.crispy-house.com/?src=qr")
  end

  it "keeps links from before the domain working" do
    get "/m/crispy/maadi"
    expect(response).to have_http_status(:ok)

    get "/m/crispy?src=qr"
    expect(response).to redirect_to("http://www.crispy-house.com/?src=qr")
  end

  it "never leaves the domain or the company because of the query" do
    other = create(:company, slug: "crispy-two")
    online_branch(other).update!(slug: "theirs")
    Current.company = company

    get "/?company_slug=crispy-two&location_slug=theirs&host=evil.example"
    expect(response).to have_http_status(:ok)
    expect(page.at("[data-controller~='menu-visit']")["data-menu-visit-url-value"]).to eq("/m/crispy/maadi/seen")

    get "/gone?company_slug=crispy-two&host=evil.example"
    expect(response).to redirect_to("http://www.crispy-house.com/")
  end

  it "counts one visitor across the front page, the branch page and the order" do
    item = create(:menu_item, company: company, name: "Koshary", base_price_cents: 5_000)
    create(:location_menu_item, location: branch, menu_item: item, available: true)
    phone = { "User-Agent" => "Mozilla/5.0 (iPhone)" }

    post "/m/crispy/maadi/seen", params: { step: "menu", tag: "qr" }, headers: phone, as: :json
    expect(response.headers["Set-Cookie"].to_s).to match(%r{menu_visitor_site=[^;]+; path=/;}i)
    post "/m/crispy/maadi/orders", params: { order: online_params(item: item).to_json }, headers: phone

    expect(MenuVisit.count).to eq(1)
    expect(OnlineOrderRequest.last.menu_visit).to eq(MenuVisit.first)
    order_path = JSON.parse(response.body)["url"]
    get order_path
    expect(page.css("a").pluck("href")).to include("/")
  end

  describe "customer sign-in" do
    include ActiveJob::TestHelper

    before { Setting.set("customer_sign_in", true) }

    def sent_code = CustomerSignIn.unseal(enqueued_jobs.select { |j| j[:job] == CustomerSignIn::SendCodeJob }.last[:args].last)

    def sign_in!(return_to:)
      post "/m/crispy/sign-in/code", params: { phone: "01001234567", return_to: return_to }
      post "/m/crispy/sign-in/verify", params: { code: sent_code }
    end

    def sign_in_link = page.at("[data-testid='menu-sign-in-link']")

    it "holds on the bare domain and on every branch, and ends everywhere" do
      get "/"
      expect(sign_in_link["href"]).to include("return_to=%2F")

      sign_in!(return_to: "/")
      expect(response).to redirect_to("http://www.crispy-house.com/")
      ["/", "/maadi", "/m/crispy/maadi"].each do |path|
        get path
        expect(sign_in_link).to be_nil, path
      end

      delete "/m/crispy/sign-in", params: { return_to: "/maadi" }
      expect(response).to redirect_to("http://www.crispy-house.com/maadi")
      ["/", "/m/crispy/maadi"].each do |path|
        get path
        expect(sign_in_link).to be_present, path
      end
    end

    it "is not disturbed by a cookie left from the /m/ address" do
      sign_in!(return_to: "/")
      old_name = "jusour_customer_#{company.id.delete('-').first(12)}"
      get "/m/crispy/maadi", headers: { "Cookie" => "#{old_name}=stale; #{cookies.to_hash.map { |k, v| "#{k}=#{v}" }.join('; ')}" }

      expect(sign_in_link).to be_nil
    end

    it "never goes back to another site" do
      ["//evil.example", "/\\evil.example", "https://evil.example/", "/admin/orders"].each do |bad|
        get "/m/crispy/sign-in", params: { return_to: bad }
        expect(page.at("input[name='return_to']")["value"]).to eq("/"), bad
      end
    end
  end

  describe "the menu saved to a phone" do
    before do
      CompanySetting.create!(company: company, app_name: "Crispy", app_icon: fixture_file_upload("storefront_product.png", "image/png"))
    end

    it "opens the branch at its short address and holds the whole domain" do
      get "/"
      get page.at("link[rel='manifest']")["href"]
      manifest = JSON.parse(response.body)
      expect(manifest).to include("start_url" => "/maadi?src=app", "scope" => "/")

      host! "localhost"
      get menu_app_manifest_path(location_id: branch.id)
      usual = JSON.parse(response.body)
      expect(usual).to include("start_url" => "/m/crispy/maadi?src=app", "scope" => "/m/crispy/", "id" => manifest["id"])
    end
  end

  it "answers the pages the menu needs" do
    get menu_app_manifest_path(location_id: branch.id)
    expect(request.path_parameters[:controller]).to eq("public/installed_apps")

    get public_customer_sign_in_path(company_slug: "crispy")
    expect(request.path_parameters[:controller]).to eq("public/customer_sign_ins")

    post public_online_order_quote_path(company_slug: "crispy", location_slug: "maadi"), params: {}, as: :json
    expect(request.path_parameters[:controller]).to eq("public/online_orders")
  end

  it "does not expose the app's own pages or another restaurant's menu" do
    other = create(:company, slug: "crispy-two")

    ["/users/sign_in", "/admin/orders", "/super_admin/auth/sign_in", "/s/crispy", "/m/#{other.slug}", "/receipts/x"].each do |path|
      get path
      expect(response).to have_http_status(:not_found), path
    end
    get "/admin"
    expect(response).to redirect_to("http://www.crispy-house.com/")
  end

  it "404s while the company is switched off" do
    company.update!(active: false)

    get "/"
    expect(response).to have_http_status(:not_found)
  end

  it "leaves the usual address and unconnected domains alone" do
    host! "localhost"
    get public_menu_path(company_slug: "crispy", location_slug: "maadi")
    expect(response).to have_http_status(:ok)

    host! "www.someone-else.com"
    get "/users/sign_in"
    expect(response).to have_http_status(:ok)
  end
end
