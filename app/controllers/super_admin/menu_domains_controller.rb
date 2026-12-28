# frozen_string_literal: true

module SuperAdmin
  # The success team connects a restaurant's own domain to its public menu (see
  # MenuDomain). Like the website domain, it only works once the domain is added
  # on Heroku and its DNS points there.
  class MenuDomainsController < BaseController
    before_action :set_company

    def edit; end

    def update
      if @company.update(menu_domain: params.dig(:company, :menu_domain))
        redirect_to super_admin_company_path(@company), notice: "Menu domain updated."
      else
        render :edit, status: :unprocessable_content
      end
    end

    private

    def set_company
      @company = Company.unscoped.find(params[:company_id])
    end
  end
end
