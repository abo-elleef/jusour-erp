# frozen_string_literal: true

module Public
  # The manifest and icon of a company's installed app (InstalledApp), and the
  # manifest of a branch menu customers save to their phones (MenuApp). Signed
  # out on purpose: phones fetch both without the user's cookies. They give away
  # only the app name and icon, and the company id cannot be guessed.
  class InstalledAppsController < ActionController::Base
    before_action :set_company, except: :menu_manifest

    def manifest
      expires_in 5.minutes, public: true
      render json: InstalledApp.new(@company).manifest, content_type: "application/manifest+json"
    end

    def menu_manifest
      location = Location.unscoped_by_company.find_by(id: params[:location_id])
      app = MenuApp.new(location, own_domain: MenuDomain.company_slug(request) == location.company.slug) if location
      return head :not_found unless app&.available?

      expires_in 5.minutes, public: true
      render json: app.manifest, content_type: "application/manifest+json"
    end

    def icon
      size = params[:size].to_i
      png = icon_png(size)
      return redirect_to("/icons/icon-#{size}.png") unless png

      expires_in 1.year, public: true
      send_data png, type: "image/png", disposition: "inline"
    end

    private

    def set_company
      @company = Company.find_by(id: params[:company_id])
      head :not_found unless @company
    end

    # nil when there is no icon, or its file cannot be read or drawn: the phone
    # then gets Jusour's icon rather than none.
    def icon_png(size)
      icon = @company.company_setting&.app_icon
      return unless icon&.attached?

      icon.variant(:"px#{size}").processed.download
    rescue StandardError => e
      Rails.logger.error("[app icon] company #{@company.id}: #{e.class}: #{e.message.to_s.first(200)}")
      nil
    end
  end
end
