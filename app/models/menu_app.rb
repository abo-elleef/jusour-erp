# frozen_string_literal: true

# A branch's public menu saved to a customer's phone as an app. The name and
# icon are the company's own, shared with the app its staff install
# (InstalledApp); without an own icon there is no menu app, so Jusour's icon
# never lands on a customer's phone.
class MenuApp
  COLOR = "#17120F" # the top of the menu page

  # The app opened the menu (see MenuVisits::Source).
  SOURCE_TAG = "app"

  # own_domain: opened on the restaurant's own domain (MenuDomain), where the
  # whole address is its menu.
  def initialize(location, own_domain: false)
    @location = location
    @own_domain = own_domain
    @company = location.company
    @installed_app = InstalledApp.new(@company)
  end

  def available?
    @company.active? && @installed_app.own_icon?
  end

  # With several public menus, each says which branch it is.
  def name
    return @installed_app.name unless several_menus?

    "#{@installed_app.name} #{@location.name}"
  end

  def manifest_path
    routes.menu_app_manifest_path(location_id: @location.id)
  end

  # The id stays the same when the branch's link is edited. The scope covers the
  # whole restaurant because order pages live beside the branch, not under it;
  # its last slash matters: browsers compare it as "begins with", and without it
  # /m/acme would also take in /m/acme-two.
  def manifest
    {
      id: "/m/?branch=#{@location.id}",
      name: name,
      short_name: name,
      start_url: start_url,
      scope: @own_domain ? "/" : "#{routes.public_menus_path(company_slug: @company.slug)}/",
      display: "standalone",
      background_color: COLOR,
      theme_color: COLOR,
      orientation: "any",
      icons: @installed_app.icons
    }
  end

  private

  # Always the branch's own address: "/" turns into the branch list as soon as a
  # second menu opens.
  def start_url
    return routes.menu_domain_branch_path(location_slug: @location.slug, src: SOURCE_TAG) if @own_domain

    routes.public_menu_path(company_slug: @company.slug, location_slug: @location.slug, src: SOURCE_TAG)
  end

  def several_menus?
    Location.unscoped_by_company.publicly_accessible.where(company_id: @company.id).count > 1
  end

  def routes
    Rails.application.routes.url_helpers
  end
end
