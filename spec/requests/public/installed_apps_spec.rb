# frozen_string_literal: true

require "rails_helper"

RSpec.describe "The company's installed app", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, name: "Crispy House") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:png) { fixture_file_upload("storefront_product.png", "image/png") }
  let(:text_file) { fixture_file_upload("not_an_image.txt", "text/plain") }
  let(:setting) { CompanySetting.find_by!(company: company) }

  before { Current.company = company }

  def manifest_for(company)
    get installed_app_manifest_path(company_id: company.id)
    expect(response).to have_http_status(:ok)
    JSON.parse(response.body)
  end

  # Width and height from the PNG header.
  def png_size(body)
    expect(body.byteslice(0, 8)).to eq("\x89PNG\r\n\x1A\n".b)
    body.byteslice(16, 8).unpack("NN")
  end

  describe "manifest and icon, signed out" do
    it "uses the company name and Jusour's icon until the company sets its own" do
      manifest = manifest_for(company)

      expect(response.media_type).to eq("application/manifest+json")
      expect(manifest).to include("name" => "Crispy House", "short_name" => "Crispy House", "start_url" => "/")
      expect(manifest["icons"].pluck("src")).to eq(["/icons/icon-192.png", "/icons/icon-512.png"])
    end

    it "uses the company's own name and icon, as square PNGs of the promised sizes" do
      sign_in owner
      patch admin_settings_path, params: { app_name: "Crispy", app_icon: png }
      sign_out owner

      manifest = manifest_for(company)
      expect(manifest["short_name"]).to eq("Crispy")

      manifest["icons"].zip([192, 512]).each do |icon, size|
        get icon["src"]
        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq("image/png")
        expect(png_size(response.body)).to eq([size, size])
      end
    end

    # Drawn as phones get them: red stays red whatever kind of file was uploaded,
    # and see-through parts become white.
    {
      "a PNG without transparency" => ["png", ->(red) { red }],
      "a see-through PNG" => ["png", ->(red) { red.bandjoin(255).embed(20, 20, 140, 140) }],
      "a JPEG" => ["jpg", ->(red) { red }],
      "a WebP" => ["webp", ->(red) { red }]
    }.each do |kind, (extension, draw)|
      it "keeps the colours of #{kind}" do
        red = (Vips::Image.black(100, 100, bands: 3) + [200, 16, 46]).cast(:uchar).copy(interpretation: :srgb)
        file = Tempfile.new(["icon", ".#{extension}"])
        draw.call(red).write_to_file(file.path)
        CompanySetting.create!(company: company, app_icon: { io: File.open(file.path), filename: "icon.#{extension}" })

        [192, 512].each do |size|
          get InstalledApp.new(company.reload).icon_path(size)
          icon = Vips::Image.new_from_buffer(response.body, "")
          expect([icon.width, icon.height, icon.bands]).to eq([size, size, 3])
          expect(icon.getpoint(size / 2, size / 2)).to match([be_within(4).of(200), be_within(4).of(16), be_within(4).of(46)])
          expect(icon.getpoint(2, 2)).to eq([255, 255, 255]) if kind.include?("see-through")
        end
      end
    end

    it "keeps companies apart" do
      other = create(:company, name: "Other Co")
      CompanySetting.create!(company: other, app_name: "Other")

      expect(manifest_for(company)["name"]).to eq("Crispy House")
      other_manifest = manifest_for(other)
      expect(other_manifest["name"]).to eq("Other")
      expect(other_manifest["id"]).not_to eq(manifest_for(company)["id"])
    end

    it "falls back to Jusour's icon when the stored file is gone" do
      CompanySetting.create!(company: company, app_icon: png)
      icon = setting.app_icon
      icon.blob.service.delete(icon.blob.key)
      get installed_app_icon_path(company_id: company.id, size: 192)

      expect(response).to redirect_to("/icons/icon-192.png")
    end

    it "is not found for an unknown company or size" do
      get installed_app_manifest_path(company_id: SecureRandom.uuid)
      expect(response).to have_http_status(:not_found)
      get installed_app_manifest_path(company_id: "nope")
      expect(response).to have_http_status(:not_found)
      expect(Rails.application.routes.recognize_path("/app-icons/#{company.id}/9999.png")[:controller])
        .not_to eq("public/installed_apps")
    rescue ActionController::RoutingError
      # No route at all for another size: just as good.
    end
  end

  describe "settings" do
    before { sign_in owner }

    it "shows the section and links the pages to the company's app" do
      patch admin_settings_path, params: { app_name: "  Crispy  ", app_icon: png }
      get admin_settings_path

      expect(response.body).to include('data-testid="settings-phone-app"')
      expect(response.body).to include(%(<link rel="manifest" href="#{installed_app_manifest_path(company_id: company.id)}">))
      expect(response.body).to include('apple-mobile-web-app-title" content="Crispy"')
      expect(response.body).to match(%r{rel="apple-touch-icon" href="/app-icons/#{company.id}/192\.png\?v=})
      expect(response.body).to include(I18n.t("push_notifications.install.title", name: "Crispy"))
    end

    it "shows iPhone users the two install steps in both languages" do
      %i[en ar].each do |locale|
        patch locale_path, params: { locale: locale }
        get admin_settings_path

        guide = Nokogiri::HTML(response.body).at_css('[data-push-notifications-target="iosGuide"]')
        expect(guide.css("li").map { |li| li.text.squish }).to eq(
          I18n.with_locale(locale) { ["1 #{I18n.t('push_notifications.ios.step_share')}", "2 #{I18n.t('push_notifications.ios.step_add')}"] }
        )
        expect(guide.css("button").size).to eq(1)
      end
    end

    it "gives a new picture a new address" do
      patch admin_settings_path, params: { app_icon: png }
      before = InstalledApp.new(company.reload).icon_path
      patch admin_settings_path, params: { app_icon: fixture_file_upload("storefront_product.png", "image/png") }

      expect(InstalledApp.new(Company.find(company.id)).icon_path).not_to eq(before)
    end

    it "removes the icon, and leaves it alone on other saves" do
      patch admin_settings_path, params: { app_icon: png }
      patch admin_settings_path, params: { receipt_footer_text: "Thanks!" }
      expect(setting.app_icon).to be_attached

      perform_enqueued_jobs { patch admin_settings_path, params: { remove_app_icon: "1" } }
      expect(CompanySetting.find_by!(company: company).app_icon).not_to be_attached
    end

    it "rejects a non-image and a name that is too long, keeping what was there" do
      patch admin_settings_path, params: { app_name: "Crispy", app_icon: png }
      patch admin_settings_path, params: { app_icon: text_file }
      expect(flash[:alert]).to be_present
      patch admin_settings_path, params: { app_name: "x" * 31 }
      expect(flash[:alert]).to be_present

      expect(setting.app_name).to eq("Crispy")
      expect(setting.app_icon.filename.to_s).to eq("storefront_product.png")
    end

    it "is closed to staff who may not change settings" do
      sign_in create(:user, company: company)
      patch admin_settings_path, params: { app_name: "Hacked" }

      expect(CompanySetting.where(company: company, app_name: "Hacked")).to be_empty
    end
  end
end
