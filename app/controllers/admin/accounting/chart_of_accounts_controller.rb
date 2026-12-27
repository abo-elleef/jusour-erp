# frozen_string_literal: true

module Admin
  module Accounting
    class ChartOfAccountsController < BaseController
      def index
        parse_date_range(default_start: Date.current.beginning_of_year)
        @show_zero = params[:show_zero].present?
        @table = ::Accounting::ChartOfAccountsTable.new(start_date: @start_date, end_date: @end_date)
      end
    end
  end
end
