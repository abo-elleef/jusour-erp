# frozen_string_literal: true

# Shared by the public menu pages: anonymous, tenant picked from the URL slug.
module PublicMenuScoped
  extend ActiveSupport::Concern

  include CurrentMenuCustomer

  included do
    skip_before_action :authenticate_user!
    before_action :set_company
    before_action :set_locale_from_company
    layout "public_menu"
    helper_method :own_menu_domain?, :menu_home_path, :menu_branch_path, :only_public_branch?
  end

  private

  def set_company
    # The domain decides first, so a query can never pick another company there.
    slug = MenuDomain.company_slug(request) || params[:company_slug]
    @company = Company.find_by!(slug: slug, active: true)
    Current.company = @company
  end

  # On the restaurant's own domain (MenuDomain) the menu lives at "/" and
  # "/<branch>"; everywhere else under /m/:company_slug.
  def own_menu_domain?
    MenuDomain.match?(request)
  end

  # The branch list, or the only branch's menu. The last slash keeps customers
  # inside the installed app (see MenuApp).
  def menu_home_path(**tags)
    return menu_domain_home_path(**tags) if own_menu_domain?

    public_menus_path(company_slug: @company.slug, trailing_slash: true, **tags)
  end

  def menu_branch_path(location, **tags)
    return public_menu_path(company_slug: @company.slug, location_slug: location.slug, **tags) unless own_menu_domain?
    return menu_home_path(**tags) if only_public_branch?(location)

    menu_domain_branch_path(location_slug: location.slug, **tags)
  end

  def only_public_branch?(location)
    @public_branch_ids ||= Location.publicly_accessible.limit(2).ids
    @public_branch_ids == [location.id]
  end

  # Cookies stay inside one restaurant: by path on the shared address, by host on
  # its own domain. There they also get their own name, because a browser that has
  # one from /m/:company_slug would send both and the old one would win.
  def menu_cookie_path
    own_menu_domain? ? "/" : "/m/#{@company.slug}"
  end

  def menu_cookie_name(name)
    own_menu_domain? ? "#{name}_site" : name.to_s
  end

  def set_location
    @location = Location.publicly_accessible.find_by!(slug: params[:location_slug])
  end

  def set_locale_from_company
    return if session[:locale].present?

    locale = @company&.locale&.to_sym
    session[:locale] = locale.to_s if locale && I18n.available_locales.include?(locale)
  end
end
