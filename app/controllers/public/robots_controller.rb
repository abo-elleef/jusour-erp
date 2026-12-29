# frozen_string_literal: true

module Public
  # robots.txt on every host. A client's own site (Storefront or MenuDomain) also
  # points search engines to its sitemap. Private pages are not listed here: a
  # page closed to crawlers can still be listed by address, so those send
  # noindex instead (see HiddenFromSearch).
  class RobotsController < ApplicationController
    skip_before_action :authenticate_user!

    def show
      lines = ["User-agent: *", "Disallow:"]
      lines += ["", "Sitemap: #{request.base_url}/sitemap.xml"] if client_site?
      render plain: "#{lines.join("\n")}\n"
    end

    private

    def client_site?
      Storefront.host_match?(request) || MenuDomain.match?(request)
    end
  end
end
