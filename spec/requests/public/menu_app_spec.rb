# frozen_string_literal: true

require "rails_helper"

RSpec.describe "The online menu saved to a customer's phone", type: :request do
  let(:company) { create(:company, name: "Crispy House", slug: "crispy") }
  let!(:branch) { online_branch(company).tap { |location| location.update!(name: "Maadi", slug: "maadi") } }

  before { Current.company = company }

  def set_icon(company, name: "")
    CompanySetting.create!(company: company, app_name: name, app_icon: fixture_file_upload("storefront_product.png", "image/png"))
  end

  # Phones fetch it signed out, on a request that knows no company.
  def manifest_for(location)
    Current.reset
    get menu_app_manifest_path(location_id: location.id)
    expect(response).to have_http_status(:ok)
    JSON.parse(response.body)
  end

  def menu_page(location = branch)
    get public_menu_path(company_slug: location.company.slug, location_slug: location.slug)
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  describe "manifest" do
    it "opens the branch's menu under the company's own name and icon, and holds the whole restaurant" do
      set_icon(company, name: "Crispy")
      manifest = manifest_for(branch)

      expect(response.media_type).to eq("application/manifest+json")
      expect(manifest).to include("name" => "Crispy", "short_name" => "Crispy", "display" => "standalone",
                                  "start_url" => "/m/crispy/maadi?src=app", "scope" => "/m/crispy/")
      expect(manifest["icons"].pluck("src")).to all(start_with("/app-icons/#{company.id}/"))
      order_page = public_online_order_path(company_slug: "crispy", token: "abc")
      expect(order_page).to start_with(manifest["scope"])
    end

    it "stays the same app when the branch's link changes" do
      set_icon(company)
      before = manifest_for(branch)
      branch.update!(slug: "maadi-new")
      after = manifest_for(branch)

      expect(after["id"]).to eq(before["id"])
      expect(after["start_url"]).to eq("/m/crispy/maadi-new?src=app")
    end

    it "says which branch it is only when the restaurant has several public menus" do
      set_icon(company, name: "Crispy")
      second = create(:location, company: company, name: "Zamalek", slug: "zamalek", public_menu_enabled: false)
      expect(manifest_for(branch)["name"]).to eq("Crispy")

      second.update!(public_menu_enabled: true)
      first_app = manifest_for(branch)
      second_app = manifest_for(second)
      expect([first_app["name"], second_app["name"]]).to eq(["Crispy Maadi", "Crispy Zamalek"])
      expect(first_app["id"]).not_to eq(second_app["id"])
    end

    it "keeps companies apart, and apart from the staff app" do
      set_icon(company)
      other = create(:company, name: "Other Co", slug: "crispy-two")
      other_branch = online_branch(other)
      set_icon(other)

      mine = manifest_for(branch)
      theirs = manifest_for(other_branch)
      expect(theirs).to include("name" => "Other Co")
      expect(theirs["start_url"]).not_to start_with(mine["scope"])
      get installed_app_manifest_path(company_id: company.id)
      expect(JSON.parse(response.body)).to include("id" => "/?app=#{company.id}", "start_url" => "/", "scope" => "/")
    end

    it "is not found without an own icon, for an inactive company or an unknown branch" do
      get menu_app_manifest_path(location_id: branch.id)
      expect(response).to have_http_status(:not_found)

      set_icon(company)
      company.update!(active: false)
      [branch.id, SecureRandom.uuid, "nope"].each do |id|
        get menu_app_manifest_path(location_id: id)
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe "pages" do
    it "links the menu to its app and carries the offer, hidden, in both languages" do
      set_icon(company, name: "Crispy")

      %i[ar en].each do |locale|
        patch locale_path, params: { locale: locale }
        page = menu_page
        expect(page.at("link[rel=manifest]")["href"]).to eq(menu_app_manifest_path(location_id: branch.id))
        expect(page.at("link[rel=apple-touch-icon]")["href"]).to start_with("/app-icons/#{company.id}/")
        expect(page.at("meta[name=apple-mobile-web-app-title]")["content"]).to eq("Crispy")

        bar = page.at("[data-testid=menu-install]")
        expect(bar.at("[data-menu-install-target=bar]")["class"].split).to include("hidden", "z-10")
        expect(bar.text).to include(I18n.t("public.menu.install.title", name: "Crispy", locale: locale),
                                    I18n.t("push_notifications.ios.step_share", locale: locale),
                                    I18n.t("push_notifications.ios.step_add", locale: locale))
        expect(bar["data-menu-install-orders-key-value"])
          .to eq(page.at("[data-controller=recent-orders]")["data-recent-orders-storage-key-value"])
      end
    end

    it "offers nothing without an own icon" do
      page = menu_page
      expect(page.at("link[rel=manifest]")).to be_nil
      expect(page.at("link[rel=apple-touch-icon]")).to be_nil
      expect(page.at("[data-testid=menu-install]")).to be_nil
    end

    it "makes no offer on a menu that takes no online orders" do
      set_icon(company)
      branch.update!(online_ordering_enabled: false)
      page = menu_page
      expect(page.at("link[rel=manifest]")).to be_present
      expect(page.at("[data-testid=menu-install]")).to be_nil
    end

    it "keeps the order page in the same app, without the offer" do
      set_icon(company)
      item = create(:menu_item, company: company, base_price_cents: 5_000)
      create(:location_menu_item, location: branch, menu_item: item, available: true)
      post public_online_orders_path(company_slug: "crispy", location_slug: "maadi"),
           params: { order: online_params(item: item).to_json }
      get response.parsed_body["url"]

      page = Nokogiri::HTML(response.body)
      expect(page.at("link[rel=manifest]")["href"]).to eq(menu_app_manifest_path(location_id: branch.id))
      expect(page.at("[data-testid=menu-install]")).to be_nil
    end

    it "gives the branch list the icon but no app of its own, and links to it from inside the app" do
      set_icon(company)
      create(:location, company: company, name: "Zamalek", slug: "zamalek", public_menu_enabled: true)
      expect(menu_page.at("a[href='/m/crispy/']")).to be_present

      get "/m/crispy/"
      page = Nokogiri::HTML(response.body)
      expect(page.at("link[rel=apple-touch-icon]")).to be_present
      expect(page.at("link[rel=manifest]")).to be_nil
    end
  end
end
