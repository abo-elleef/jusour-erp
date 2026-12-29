# frozen_string_literal: true

module SuperAdmin
  # Google Search Console's "HTML tag", for a client who cannot add a DNS record:
  # it proves the client's website or menu domain is ours to register.
  class GoogleVerificationsController < BaseController
    before_action :set_company

    def edit; end

    def update
      if @company.update(google_site_verification: params.dig(:company, :google_site_verification))
        redirect_to super_admin_company_path(@company), notice: "Google verification updated."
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
