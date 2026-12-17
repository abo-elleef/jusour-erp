# frozen_string_literal: true

module SuperAdmin
  class DashboardController < BaseController
    def index
      @companies = Company.unscoped.order(:name).to_a
      @branch_counts = Location.unscoped.group(:company_id).count
      @sales = CompanySales.call(@companies)
    end
  end
end
