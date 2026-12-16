# frozen_string_literal: true

module Admin
  module Customers
    # The Merged tab of the customers list: duplicates that were merged away,
    # and the customer each one became.
    class MergedController < Admin::BaseController
      include CustomerListTabs

      SORTS = { "name" => "customers.name", "merged_at" => "customers.merged_at" }.freeze

      def index
        authorize ::Customer, :merge?
        @customer_tabs = customer_list_tabs
        @sort = params[:sort].presence_in(SORTS.keys) || "merged_at"
        @direction = params[:dir] == "asc" ? "asc" : "desc"
        @query = params[:q].to_s.strip

        scope = ::Customer.merged_duplicates.includes(:merged_into, :merged_by)
        scope = search(scope) if @query.present?
        @pagy, @customers = pagy(:offset,
          scope.order(Arel.sql("#{SORTS.fetch(@sort)} #{@direction} NULLS LAST"), id: :asc), limit: 25)
      end

      private

      # By the duplicate's own name or old code, or by the customer it became.
      def search(scope)
        term = "%#{::Customer.sanitize_sql_like(@query)}%"
        survivors = ::Customer.including_merged.where("customers.name ILIKE :q OR customers.legacy_code ILIKE :q", q: term)
        scope.where("customers.name ILIKE :q OR customers.legacy_code ILIKE :q", q: term)
             .or(scope.where(merged_into_id: survivors.select(:id)))
      end
    end
  end
end
