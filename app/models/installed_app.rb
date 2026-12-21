# frozen_string_literal: true

# How the admin app looks once a company's staff install it on a phone: the
# name and icon on the home screen, and the icon on push notifications.
# Everything falls back to Jusour's own.
class InstalledApp
  DEFAULT_NAME = "Jusour"
  COLOR = "#0b2a4a"

  def initialize(company)
    @company = company
  end

  def name
    setting&.app_name.presence || @company&.name.presence || DEFAULT_NAME
  end

  # The address changes with the picture, so phones and browsers may keep it.
  def icon_path(size = 192)
    return "/icons/icon-#{size}.png" unless own_icon?

    routes.installed_app_icon_path(company_id: @company.id, size: size, v: setting.app_icon.blob.key.first(8))
  end

  def manifest_path
    @company ? routes.installed_app_manifest_path(company_id: @company.id) : "/app-manifest.json"
  end

  # The id is per company: the browser treats two companies as two apps, so
  # signing in to another one never repaints an icon already installed.
  def manifest
    {
      id: "/?app=#{@company.id}",
      name: name,
      short_name: name,
      start_url: "/",
      scope: "/",
      display: "standalone",
      background_color: COLOR,
      theme_color: COLOR,
      orientation: "any",
      icons: HasAppIcon::APP_ICON_SIZES.map { |size| { src: icon_path(size), sizes: "#{size}x#{size}", type: "image/png" } }
    }
  end

  private

  def own_icon?
    setting&.app_icon&.attached? && setting.app_icon.persisted?
  end

  def setting
    @company&.company_setting
  end

  def routes
    Rails.application.routes.url_helpers
  end
end
