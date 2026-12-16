# frozen_string_literal: true

module Admin
  module Customers
    # Merge a duplicate into this customer: find it, compare the two side by
    # side, confirm. The work is ::Customers::Merge.
    class MergesController < Admin::BaseController
      RESULTS_LIMIT = 20

      before_action :set_customer

      def new
        @duplicate = find_duplicate
        @duplicate ? load_comparison : load_candidates
      end

      def create
        @duplicate = find_duplicate
        if @duplicate.nil?
          return redirect_to new_admin_customer_merge_path(@customer), alert: t("customers.merge.choose_first")
        end

        ::Customers::Merge.new(survivor: @customer, duplicates: [@duplicate], by: current_user).call
        redirect_to admin_customer_path(@customer),
          notice: t("customers.merge.done", duplicate: @duplicate.display_name, survivor: @customer.display_name)
      rescue ::Customers::Merge::Error => e
        redirect_to new_admin_customer_merge_path(@customer, duplicate_id: @duplicate.id), alert: e.message
      end

      private

      def set_customer
        @customer = ::Customer.kept.find(params[:customer_id])
        authorize @customer, :merge?
      end

      def candidates
        ::Customer.kept.where.not(id: @customer.id)
      end

      def find_duplicate
        candidates.find_by(id: params[:duplicate_id]) if params[:duplicate_id].present?
      end

      def load_comparison
        @merge = ::Customers::Merge.new(survivor: @customer, duplicates: [@duplicate], by: current_user)
        @refusal = @merge.refusal
        @rows = [@customer, @duplicate].index_with { |customer| counts_for(customer) }
      end

      def counts_for(customer)
        {
          invoices: customer.customer_invoices.count,
          credit_notes: customer.credit_notes.count,
          vouchers: ::Voucher.where(party_type: "Customer", party_id: customer.id).count,
          tickets: customer.tickets.count,
          activities: customer.customer_activities.count
        }
      end

      # What was searched for, or (before any search) customers with this same
      # name, ignoring the number old imports put after a repeated name.
      def load_candidates
        @query = params[:q].to_s.strip
        scope = @query.present? ? matching(@query) : same_name
        @candidates = scope.select("customers.*", "(#{::Customer.last_invoice_date_sql}) AS last_invoice_date")
                           .includes(:assigned_user).limit(RESULTS_LIMIT)
      end

      def matching(query)
        query = query.tr(::ContactPhones::ARABIC_DIGITS, ::ContactPhones::LATIN_DIGITS)
        term = "%#{::Customer.sanitize_sql_like(query)}%"
        exact_code_first = ::Customer.sanitize_sql_array(["(customers.legacy_code = ?) DESC NULLS LAST", query])
        candidates.where("customers.name ILIKE :q OR customers.phone LIKE :q OR customers.phone_secondary LIKE :q " \
                         "OR customers.email ILIKE :q OR customers.legacy_code LIKE :q", q: term)
                  .order(Arel.sql(exact_code_first), :name, :id)
      end

      BASE_NAME_SQL = "lower(btrim(regexp_replace(regexp_replace(%s, '[0-9٠-٩[:space:]]+$', ''), '[[:space:]]+', ' ', 'g')))"

      def same_name
        return candidates.none if @customer.name.blank?

        candidates.where("#{format(BASE_NAME_SQL, "customers.name")} = #{format(BASE_NAME_SQL, "?")}", @customer.name)
                  .where("#{format(BASE_NAME_SQL, "customers.name")} <> ''").order(:name, :id)
      end
    end
  end
end
