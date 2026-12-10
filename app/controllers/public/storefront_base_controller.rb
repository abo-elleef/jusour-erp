# frozen_string_literal: true

module Public
  # Shared lookup for the public storefront. The same pages answer two ways:
  # by path (/s/:company_slug/...) and on the storefront's own subdomain or custom
  # domain, where there is no slug in the URL and the host picks the company.
  # Links inside the pages are built with storefront_*_path so they stay in
  # whichever form the visitor arrived by.
  class StorefrontBaseController < ApplicationController
    skip_before_action :authenticate_user!
    before_action :set_storefront
    before_action :redirect_to_custom_domain
    before_action :set_locale_from_company
    before_action :load_storefront_categories

    layout "storefront"

    helper_method :storefront_home_path, :storefront_product_path, :storefront_product_url, :storefront_page_path,
      :storefront_page_url, :via_host?, :storefront_route, :storefront_bundle_path, :storefront_bundle_url

    private

    def set_storefront
      if via_host?
        @storefront = Storefront.enabled_for_host(request.host)
        raise ActiveRecord::RecordNotFound if @storefront.nil?

        @company = @storefront.company
        Current.company = @company
      else
        @company = Company.find_by!(slug: params[:company_slug], active: true)
        Current.company = @company
        @storefront = Storefront.find_by!(enabled: true)
      end

      raise ActiveRecord::RecordNotFound unless @company.feature_enabled?(:storefront)
    end

    # Once a company's own domain is connected, its subdomain sends visitors
    # (and search engines) there for good, path and query kept. The /s/:slug
    # path stays as it is — it's the fallback link admins share and preview.
    def redirect_to_custom_domain
      return unless via_host? && @storefront.custom_domain.present? && (request.get? || request.head?)
      return if request.host.casecmp?(@storefront.custom_domain)

      redirect_to "#{@storefront.custom_domain_url}#{request.fullpath}", status: :moved_permanently,
        allow_other_host: true
    end

    def via_host?
      params[:company_slug].blank?
    end

    def storefront_home_path(**query)
      via_host? ? storefront_host_home_path(**query) : public_storefront_home_path(company_slug: @company.slug, **query)
    end

    # Checkout paths in whichever form the visitor arrived by:
    # storefront_route(:basket), storefront_route(:order, token: ...).
    def storefront_route(name, **args)
      if via_host?
        helpers.public_send(:"storefront_host_#{name}_path", **args)
      else
        helpers.public_send(:"public_storefront_#{name}_path", company_slug: @company.slug, **args)
      end
    end

    def storefront_product_path(listing)
      if via_host?
        storefront_host_product_path(listing_slug: listing.slug)
      else
        public_storefront_product_path(company_slug: @company.slug, listing_slug: listing.slug)
      end
    end

    def storefront_product_url(listing)
      if via_host?
        storefront_host_product_url(listing_slug: listing.slug)
      else
        public_storefront_product_url(company_slug: @company.slug, listing_slug: listing.slug)
      end
    end

    def storefront_bundle_path(bundle)
      if via_host?
        storefront_host_bundle_path(bundle_slug: bundle.slug)
      else
        public_storefront_bundle_path(company_slug: @company.slug, bundle_slug: bundle.slug)
      end
    end

    def storefront_bundle_url(bundle)
      if via_host?
        storefront_host_bundle_url(bundle_slug: bundle.slug)
      else
        public_storefront_bundle_url(company_slug: @company.slug, bundle_slug: bundle.slug)
      end
    end

    def storefront_page_path(page)
      if via_host?
        storefront_host_page_path(page_slot: page.to_param_slot)
      else
        public_storefront_page_path(company_slug: @company.slug, page_slot: page.to_param_slot)
      end
    end

    def storefront_page_url(page)
      if via_host?
        storefront_host_page_url(page_slot: page.to_param_slot)
      else
        public_storefront_page_url(company_slug: @company.slug, page_slot: page.to_param_slot)
      end
    end

    def set_locale_from_company
      return if session[:locale].present? || params[:locale].present?

      locale = @company&.locale&.to_sym
      return unless locale && I18n.available_locales.include?(locale)

      session[:locale] = locale.to_s
      I18n.locale = locale
    end

    # Few rows per company; loaded once so every category name and tile on the
    # page comes from memory (see StorefrontHelper#storefront_category_name).
    def load_storefront_categories
      @storefront_categories = StorefrontCategory.includes(image_attachment: :blob).index_by(&:ingredient_category_id)
      @live_pages = @storefront.live_pages
    end

    def visible_listings
      StorefrontListing.visible.includes(ingredient: %i[ingredient_category unit_ref], images_attachments: :blob)
    end

    # Bundles the site shows and sells (published, sellable today, priced).
    # A bundle is its price, so a site that hides prices shows none.
    def visible_bundles
      return Bundle.none unless @storefront.show_prices?

      Bundle.storefront_visible.includes({ bundle_items: %i[ingredient product_family] }, images_attachments: :blob).ordered
    end
  end
end
