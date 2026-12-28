# frozen_string_literal: true

# A restaurant's own domain (Company#menu_domain) for its public menu: one per
# company, all branches under it. "/" is the branch list, or the menu itself
# when only one branch has one, and "/<branch>" is that branch's menu. Sign-in and
# order pages, and links from before the domain, stay under /m/:company_slug;
# nothing else of the app answers there. The distribution counterpart is
# Storefront#custom_domain.
class MenuDomain
  ENV_KEY = "saqr.menu_domain_company_slug"
  # What the menu pages load besides /m/:company_slug: photos, the saved-menu
  # manifest and its icon.
  ASSET_PREFIXES = %w[/rails/ /menu-app-manifest/ /app-icons/].freeze

  class << self
    # Route constraint. One indexed lookup, kept for the rest of the request, and
    # none at all on the platform's own hosts.
    def match?(request)
      company_slug(request).present?
    end

    # True for every page a menu domain must not serve: staff sign-in, admin,
    # and other companies' menus.
    def blocked?(request)
      slug = company_slug(request)
      return false if slug.blank?

      path = request.path
      menu_root = "/m/#{slug}"
      path != menu_root && !path.start_with?("#{menu_root}/", *ASSET_PREFIXES)
    end

    def company_slug(request)
      request.env.fetch(ENV_KEY) { request.env[ENV_KEY] = find_slug(request.host) }
    end

    private

    # A switched-off company still matches: its menu then answers 404 rather
    # than Jusour's own pages appearing on the restaurant's domain.
    def find_slug(host)
      domain = Storefront.custom_domain_from_host(host)
      domain && Company.where("lower(menu_domain) = ?", domain).pick(:slug)
    end
  end
end
