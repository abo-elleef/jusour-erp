# frozen_string_literal: true

require "rails_helper"

RSpec.describe "What search engines read on the public pages", type: :request do
  def page = Nokogiri::HTML(response.body)
  def canonical = page.at("link[rel='canonical']")&.[]("href")
  def description = page.at("meta[name='description']")["content"]
  def structured_data = page.css("script[type='application/ld+json']").map { |node| JSON.parse(node.text) }
  def sitemap_urls = Nokogiri::XML(response.body).remove_namespaces!.xpath("//loc").map(&:text)

  def photo
    { io: Rails.root.join("public/apple-touch-icon.png").open, filename: "photo.png", content_type: "image/png" }
  end

  describe "restaurant menu" do
    let(:company) do
      create(:company, name: "Crispy House", slug: "crispy", currency: "EGP", locale: "ar", menu_domain: "www.crispy-house.com")
    end
    let!(:branch) do
      create(:location, company: company, name: "Maadi", slug: "maadi", location_type: "branch", active: true,
        public_menu_enabled: true, address: "9 Road 9, Maadi", phone: "0100000000")
    end
    let!(:item) do
      category = create(:category, company: company, name: "Fried chicken")
      create(:menu_item, company: company, category: category, name: "Bucket </script><b>", base_price_cents: 12_550)
    end

    before do
      Current.company = company
      create(:location_menu_item, location: branch, menu_item: item, available: true, price_override_cents: 13_000)
      host! "www.crispy-house.com"
    end

    def add_branch
      create(:location, company: company, name: "Zamalek", slug: "zamalek", location_type: "branch", active: true,
        public_menu_enabled: true)
    end

    it "names the bare domain as the one address of an only branch" do
      ["/?src=qr", "/maadi", "/m/crispy/maadi"].each do |path|
        get path
        expect(canonical).to eq("https://www.crispy-house.com/"), path
      end

      host! "localhost"
      get "/m/crispy/maadi"
      expect(canonical).to eq("https://www.crispy-house.com/")
    end

    it "gives each of several branches its own address" do
      add_branch

      get "/"
      expect(canonical).to eq("https://www.crispy-house.com/")
      expect(description).to include("Maadi", "Zamalek")
      get "/maadi"
      expect(canonical).to eq("https://www.crispy-house.com/maadi")
      expect(page.title).to eq("Crispy House Maadi — المنيو والأسعار")
    end

    it "uses the shared address, without tags, before a domain is connected" do
      company.update!(menu_domain: nil)
      host! "localhost"

      get "/m/crispy/maadi?src=qr"
      expect(canonical).to eq("http://localhost/m/crispy/maadi")
    end

    it "says what the restaurant sells and where" do
      get "/"

      expect(page.title).to eq("Crispy House — المنيو والأسعار")
      expect(description).to include("Crispy House", "Fried chicken", "9 Road 9, Maadi")
      expect(description).not_to include("اطلب أونلاين")
    end

    it "describes the restaurant and its menu at the branch's own prices" do
      get "/"

      data = structured_data.sole
      expect(data).to include("@type" => "Restaurant", "name" => "Crispy House", "url" => "https://www.crispy-house.com/",
        "telephone" => "0100000000", "address" => "9 Road 9, Maadi")
      expect(data).not_to have_key("openingHours")
      section = data["hasMenu"]["hasMenuSection"].sole
      expect(section["name"]).to eq("Fried chicken")
      expect(section["hasMenuItem"].sole).to include("name" => "Bucket </script><b>",
        "offers" => { "@type" => "Offer", "price" => "130.00", "priceCurrency" => "EGP" })
    end

    it "lists the menu's addresses in a sitemap" do
      get "/sitemap.xml"
      expect(response.media_type).to eq("application/xml")
      expect(sitemap_urls).to eq(["https://www.crispy-house.com/"])

      add_branch
      get "/sitemap.xml"
      expect(sitemap_urls).to contain_exactly("https://www.crispy-house.com/", "https://www.crispy-house.com/maadi",
        "https://www.crispy-house.com/zamalek")
    end

    it "points crawlers to the sitemap" do
      get "/robots.txt"
      expect(response.media_type).to eq("text/plain")
      expect(response.body).to eq("User-agent: *\nDisallow:\n\nSitemap: http://www.crispy-house.com/sitemap.xml\n")
    end

    it "shows Google's verification tag on the restaurant's own domain only" do
      company.update!(google_site_verification: "abcDEF123_-abcDEF123456")
      verification = -> { page.at("meta[name='google-site-verification']")&.[]("content") }

      get "/"
      expect(verification.call).to eq("abcDEF123_-abcDEF123456")

      host! "localhost"
      get "/m/crispy/maadi"
      expect(verification.call).to be_nil
    end

    it "keeps customer pages out of search, and the menu in" do
      Setting.set("customer_sign_in", true)
      get "/m/crispy/sign-in"
      expect(response).to have_http_status(:ok)
      expect(response.headers["X-Robots-Tag"]).to eq("noindex")

      get "/"
      expect(response.headers["X-Robots-Tag"]).to be_nil
    end
  end

  describe "storefront" do
    let(:company) { create(:company, business_type: "distribution", name: "Acme Dental", slug: "acme-dental", currency: "EGP") }
    let!(:storefront) do
      Current.company = company
      Storefront.create!(company: company, enabled: true, subdomain: "acme", custom_domain: "www.acme-dental.com")
    end
    let!(:listing) do
      ingredient = create(:ingredient, company: company, name: "Mouth mirror", selling_price_cents: 4_500)
      StorefrontListing.create!(company: company, ingredient: ingredient, description: "Stainless steel.")
    end

    before do
      Current.company = company
      host! "www.acme-dental.com"
    end

    it "describes a product with its price and a full photo address" do
      listing.images.attach(photo)
      get "/p/#{listing.slug}"

      data = structured_data.sole
      expect(data).to include("@type" => "Product", "name" => "Mouth mirror", "description" => "Stainless steel.")
      expect(data["offers"]).to eq("@type" => "Offer", "price" => "45.00", "priceCurrency" => "EGP",
        "url" => "https://www.acme-dental.com/p/#{listing.slug}")
      expect(data["image"]).to start_with("http://www.acme-dental.com/rails/")
      expect(page.at("meta[property='og:image']")["content"]).to eq(data["image"])
    end

    it "gives no product data when prices are hidden or missing" do
      storefront.update!(show_prices: false)
      get "/p/#{listing.slug}"
      expect(structured_data).to be_empty

      storefront.update!(show_prices: true)
      listing.ingredient.update!(selling_price_cents: 0)
      get "/p/#{listing.slug}"
      expect(structured_data).to be_empty
    end

    it "shows Google's verification tag on the company's own domain only" do
      get "/"
      expect(response.body).not_to include("google-site-verification")

      company.update!(google_site_verification: "abcDEF123_-abcDEF123456")
      get "/"
      expect(page.at("head meta[name='google-site-verification']")["content"]).to eq("abcDEF123_-abcDEF123456")

      host! "localhost"
      get "/s/acme-dental"
      expect(response.body).not_to include("google-site-verification")
    end

    it "names the company's own domain on the /s/ address, and only once connected" do
      host! "localhost"
      get "/s/acme-dental"
      expect(canonical).to eq("https://www.acme-dental.com/")
      get "/s/acme-dental/p/#{listing.slug}"
      expect(canonical).to eq("https://www.acme-dental.com/p/#{listing.slug}")

      storefront.update!(custom_domain: nil)
      get "/s/acme-dental/p/#{listing.slug}"
      expect(canonical).to eq("http://localhost/s/acme-dental/p/#{listing.slug}")
    end

    it "points crawlers to the sitemap" do
      get "/robots.txt"
      expect(response.body).to include("Sitemap: http://www.acme-dental.com/sitemap.xml")
    end
  end

  it "hides every page that belongs to one customer or employee" do
    [Public::OnlineOrdersController, Public::StorefrontOrdersController, Public::CustomerSignInsController,
     ReceiptsController, StaffPayrollController].each do |controller|
      expect(controller.ancestors).to include(HiddenFromSearch), controller.name
    end
  end

  it "allows crawling on the platform's own host, with no sitemap" do
    host! "localhost"
    get "/robots.txt"
    expect(response.body).to eq("User-agent: *\nDisallow:\n")
  end
end
