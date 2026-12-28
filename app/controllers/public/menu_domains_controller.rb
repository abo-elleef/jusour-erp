# frozen_string_literal: true

module Public
  # The short addresses of a restaurant's own domain (see MenuDomain). They
  # redirect to the /m/ pages because customer sign-in, visit counting and the
  # saved menu are all tied to that path. The visit tags (?src=) are kept.
  class MenuDomainsController < ActionController::Base
    def home
      redirect_to public_menus_path(company_slug: company_slug, trailing_slash: true, **tags)
    end

    def branch
      redirect_to public_menu_path(company_slug: company_slug, location_slug: params[:location_slug], **tags)
    end

    private

    def company_slug = MenuDomain.company_slug(request)

    # Only the visit tags, so the query can never set a redirect's host.
    def tags = params.permit(:src, :utm_source).to_h.symbolize_keys
  end
end
