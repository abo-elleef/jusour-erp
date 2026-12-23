# frozen_string_literal: true

require "csv"

module Admin
  class CustomersController < BaseController
    include DueFollowUpFilter
    include CustomerListTabs

    TAB_FRAME = "customer_tab"

    before_action :set_customer, only: %i[show statement edit update destroy restore destroy_permanently block unblock]

    def index
      authorize Customer
      if request.format.csv? && !policy(Customer).export?
        return redirect_to admin_customers_path, alert: t("flash.unauthorized")
      end

      # A sales rep without sales:see_all lists their own customers only
      # (Sales::OwnershipScope); restaurants are never narrowed.
      @can_view_deleted = policy(Customer).view_deleted?
      @deleted_tab = @can_view_deleted && params[:deleted].present?
      everyone = ownership.customers
      visible = @deleted_tab ? everyone.deleted.includes(:deleted_by) : everyone.kept
      @customer_tabs = customer_list_tabs
      @q = visible.ransack(params[:q])
      @sort = parse_index_sort_param
      @direction = parse_index_sort_direction_param
      @joined_from = parse_date_param(:joined_from)
      @joined_to = parse_date_param(:joined_to)
      @orders_from = parse_date_param(:orders_from)
      @orders_to = parse_date_param(:orders_to)
      @orders_filtered = @orders_from.present? || @orders_to.present?
      @show_last_invoice = Current.company&.feature_enabled?(:ar_credit_sales)
      scope = joined_scope(@q.result)
      scope = filter_by_salesperson(scope)
      scope = filter_by_balance(scope)
      @show_follow_up = ::Sales::OwnershipScope.applies_to?(Current.company)
      if @show_follow_up
        # Counted before the due filter itself, so ticking a switch doesn't make
        # the numbers look like they changed.
        @due_today, @due_overdue = due_follow_up_switches
        @due_today_count = filter_due_follow_ups(scope, today: true, overdue: false).count
        @due_overdue_count = filter_due_follow_ups(scope, today: false, overdue: true).count
        scope = filter_due_follow_ups(scope, today: @due_today, overdue: @due_overdue)
      end
      scope = with_order_stats(scope)

      if request.format.csv?
        return send_data customers_csv(sorted(scope)),
                         filename: "customers-#{Date.current.iso8601}.csv",
                         type: "text/csv; charset=utf-8"
      end

      @date_filtered = @joined_from.present? || @joined_to.present?
      @filtered = @date_filtered || @orders_filtered || @salesperson_filter.present? || @balance_filter.present? ||
        @due_today || @due_overdue ||
        (params[:q].present? && params[:q].to_unsafe_h.values.any?(&:present?))
      @show_salesperson = ::Sales::OwnershipScope.applies_to?(Current.company)
      @salespeople = salespeople if ownership.manages_assignment?
      @pagy, @customers = pagy(
        :offset,
        sorted(@show_salesperson ? scope.includes(:assigned_user) : scope),
        limit: 25
      )
    end

    # Shell (header, stat cards) + one Turbo frame that lazy-loads the active
    # tab from this same URL (?tab=), like the supplier and staff pages: a
    # customer we keep selling to and following up with collects long lists.
    def show
      authorize @customer
      @tabs = visible_tabs
      @tab = @tabs.include?(params[:tab]) ? params[:tab] : @tabs.first
      # The "Confirmed lost" badge: an at-risk decision newer than the last purchase.
      if turbo_frame_request_id != TAB_FRAME && ::Sales::OwnershipScope.applies_to?(Current.company)
        @lost_decision = ::Sales::AtRiskWork.lost_decision_for(@customer)
      end

      if turbo_frame_request_id == TAB_FRAME
        send(:"load_#{@tab}_tab")
        # The admin layout is set explicitly and would override turbo-rails'
        # bare frame layout.
        render "tab", layout: "turbo_rails/frame"
      end
    end

    # Standalone, printable statement of account. The Statement tab renders the
    # same partial; this page exists to print or send to the customer.
    def statement
      authorize @customer, :show?
      raise ActiveRecord::RecordNotFound unless invoices_visible?

      load_account_statement
    end

    def new
      @customer = Customer.new
      @customer.addresses.build
      @salespeople = salespeople if ownership.manages_assignment?
      authorize @customer
    end

    def create
      @customer = Customer.new(customer_params)
      # A limited rep's new customer is theirs, so it doesn't vanish on save.
      @customer.assigned_user = current_user if ownership.limited?
      authorize @customer
      if @customer.save
        redirect_to after_create_path(@customer), notice: t("flash.customer.created")
      else
        @salespeople = salespeople if ownership.manages_assignment?
        render :new, status: :unprocessable_entity
      end
    end

    def edit
      authorize @customer
      @customer.addresses.build if @customer.addresses.empty?
      @salespeople = salespeople if ownership.manages_assignment?
    end

    def update
      authorize @customer
      if @customer.update(customer_params)
        redirect_to admin_customer_path(@customer), notice: t("flash.customer.updated")
      else
        @salespeople = salespeople if ownership.manages_assignment?
        render :edit, status: :unprocessable_entity
      end
    end

    def destroy
      authorize @customer
      if @customer.soft_delete(by: current_user)
        redirect_to admin_customers_path, notice: t("flash.customer.removed")
      else
        redirect_to admin_customer_path(@customer), alert: cannot_delete_message(@customer.errors.full_messages)
      end
    end

    def restore
      authorize @customer
      @customer.restore!(by: current_user)
      redirect_to admin_customer_path(@customer), notice: t("flash.customer.restored")
    end

    def destroy_permanently
      authorize @customer
      result = ::Customers::DestroyPermanently.call(@customer)
      if result.success?
        redirect_to admin_customers_path(deleted: 1), notice: t("flash.customer.destroyed")
      else
        redirect_to admin_customer_path(@customer), alert: cannot_delete_message(result.errors)
      end
    end

    # Blocks the customer from placing self-orders on the public menu.
    def block
      authorize @customer
      reason = params[:blocked_reason].to_s.strip
      if reason.blank?
        redirect_to admin_customer_path(@customer), alert: t("flash.customer.block_reason_required")
        return
      end

      @customer.block!(by: current_user, reason: reason)
      redirect_to admin_customer_path(@customer), notice: t("flash.customer.blocked")
    end

    def unblock
      authorize @customer
      @customer.unblock!
      redirect_to admin_customer_path(@customer), notice: t("flash.customer.unblocked")
    end

    private

    TAB_PAGE_SIZE = 25

    def cannot_delete_message(reasons)
      t("flash.customer.cannot_delete", reasons: reasons.to_sentence)
    end

    # Which tabs this customer page has. Activity and the lead's history exist
    # only where the distribution sales area does (Sales::OwnershipScope); a
    # sales customer shows Orders/Loyalty only once it has any.
    def visible_tabs
      sales = ::Sales::OwnershipScope.applies_to?(Current.company)
      @sales_area = sales
      @tab_counts = {}
      tabs = ["overview"]
      if sales
        tabs << "activity"
        @tab_counts["activity"] = @customer.customer_activities.count
        if ::Ticket.worker?(current_user)
          tabs << "tickets"
          @tab_counts["tickets"] = ::Sales::OwnershipScope.for(current_user).tickets(@customer.tickets).count
        end
        if @customer.originating_lead_id
          tabs << "lead_history"
          @tab_counts["lead_history"] = ::LeadActivity.where(lead_id: @customer.originating_lead_id).count
        end
      end
      if invoices_visible?
        tabs << "statement"
        tabs << "invoices"
        @tab_counts["invoices"] = @customer.customer_invoices.count
        tabs << "credit_notes"
        @tab_counts["credit_notes"] = customer_credit_notes.count
      end
      tabs << "orders" if !sales || @customer.orders.exists?
      tabs << "loyalty" if !sales || @customer.loyalty_transactions.exists?
      tabs
    end

    def invoices_visible?
      current_user.can?("customers:manage") && Current.company&.feature_enabled?(:ar_credit_sales)
    end

    # The customer's details: block status, online-order summary, numbers,
    # the lead it came from, addresses. The lists live in their own tabs.
    def load_overview_tab
      @online_request_counts = OnlineOrderRequest.where(customer: @customer).group(:status).count
      load_origin if @sales_area
    end

    # Bazzar slice F: the customer's own timeline since it became a customer.
    def load_activity_tab
      @activity = ::CustomerActivity.new(customer: @customer,
        next_follow_up_on: ::CustomerActivity.suggested_next_follow_up)
      @can_log_activity = current_user.can?(::Admin::Customers::CustomerActivitiesController::PERMISSION)
      @activities_pagy, @activities = pagy(:offset, @customer.customer_activities.includes(:user, :customer, comments: :user).recent,
        limit: TAB_PAGE_SIZE)
    end

    # Bazzar slice G1: this customer's tickets (the ones this user may see),
    # open ones first, and the button to open a new one.
    def load_tickets_tab
      scope = ownership.tickets(@customer.tickets)
        .includes(:assigned_user, :ticket_category, :customer_invoice, :customer)
        .order(Arel.sql("CASE WHEN tickets.status IN ('open', 'in_progress') THEN 0 ELSE 1 END"), number: :desc)
      @tickets_pagy, @tickets = pagy(:offset, scope, limit: TAB_PAGE_SIZE)
    end

    # The lead it came from and that lead's timeline, read-only.
    def load_lead_history_tab
      @lead_activities_pagy, @lead_activities = pagy(:offset,
        ::LeadActivity.where(lead_id: @customer.originating_lead_id).includes(:user, :lead, comments: :user).recent,
        limit: TAB_PAGE_SIZE)
    end

    # Statement of account: dated movements with a running balance. Credit
    # limits and aging are left off for now (they return with the customer
    # credit work); credit notes and receipts have their own tab and form.
    def load_statement_tab
      load_account_statement
    end

    # URL params only, like the supplier and staff statements: a statement is
    # printed or sent, so its range belongs in the link.
    def load_account_statement
      start_date = parse_date_param(:start_date) || Date.current.beginning_of_year
      end_date = parse_date_param(:end_date) || Date.current
      start_date, end_date = end_date, start_date if start_date > end_date
      @account_statement = ::Accounting::CustomerStatementService.new(
        @customer, start_date: start_date, end_date: end_date
      ).call
    end

    def load_invoices_tab
      @invoices_pagy, @invoices = pagy(:offset,
        @customer.customer_invoices.includes(:location).order(invoice_date: :desc, created_at: :desc),
        limit: TAB_PAGE_SIZE)
    end

    # The customer's credit notes, the same ones the credit notes list shows
    # this user (a rep sees their own), newest first.
    def load_credit_notes_tab
      @credit_notes_pagy, @credit_notes = pagy(:offset,
        customer_credit_notes.includes(:customer_invoice, :user)
          .order(credit_note_date: :desc, created_at: :desc, id: :desc),
        limit: TAB_PAGE_SIZE)
    end

    def customer_credit_notes
      ::Sales::OwnershipScope.for(current_user).credit_notes(@customer.credit_notes)
    end

    # Orders tab columns the user can sort by (?sort=&dir=), newest first by
    # default. "date" is when the order was placed (drafts: when opened), the
    # same time the table shows. Order number is not sortable: it resets daily
    # per branch, so date already gives its order.
    ORDER_TAB_SORTS = {
      "date" => "COALESCE(orders.placed_at, orders.created_at)",
      "location" => "locations.name",
      "order_type" => "orders.order_type",
      "items" => "(SELECT COUNT(*) FROM order_items oi WHERE oi.order_id = orders.id)",
      "discount" => "orders.discount_cents",
      "total" => "COALESCE(orders.total_cents, 0)",
      "status" => "orders.status"
    }.freeze

    def load_orders_tab
      @orders_sort = ORDER_TAB_SORTS.key?(params[:sort]) ? params[:sort] : "date"
      @orders_direction = params[:dir] == "asc" ? "asc" : "desc"
      sort_sql = ORDER_TAB_SORTS.fetch(@orders_sort)

      @orders_pagy, @orders = pagy(:offset, @customer.orders
        .left_joins(:location)
        .includes(:location, :delivery_area, :payments, :order_items, :order_discounts)
        .order(Arel.sql("#{sort_sql} #{@orders_direction} NULLS LAST, orders.created_at DESC, orders.id DESC")),
        limit: TAB_PAGE_SIZE)
    end

    def load_loyalty_tab
      @loyalty_pagy, @loyalty_transactions = pagy(:offset, @customer.loyalty_transactions.order(created_at: :desc),
        limit: TAB_PAGE_SIZE)
    end

    def load_origin
      @lead = @customer.originating_lead
      return unless @lead

      @lead_linkable = Current.company.feature_enabled?(:leads) && current_user.can?("leads:view") &&
        ownership.can_see_lead?(@lead)
    end

    # Someone else's customer is a 404 for a limited rep (Sales::OwnershipScope).
    def set_customer
      @customer = ownership.customers(Customer.includes(:addresses)).find_by(id: params[:id])
      return if @customer

      # An old link to a merged duplicate opens the customer it became.
      merged = Customer.including_merged.where.not(merged_into_id: nil).find_by(id: params[:id])
      raise ActiveRecord::RecordNotFound unless merged

      redirect_to admin_customer_path(merged.merge_survivor),
        notice: t("customers.merge.redirected", name: merged.display_name.to_s, code: merged.legacy_code.to_s)
    end

    def ownership
      @ownership ||= ::Sales::OwnershipScope.for(current_user)
    end

    def salespeople
      User.where(company_id: Current.company.id).active.order(:name)
    end

    # "Salesperson" filter: one person, or "none" for the unassigned ones a
    # manager still has to hand out.
    def filter_by_salesperson(scope)
      return scope unless ownership.manages_assignment?

      @salesperson_filter = params[:assigned_user_id].presence
      case @salesperson_filter
      when nil then scope
      when "none" then scope.where(assigned_user_id: nil)
      else scope.where(assigned_user_id: @salesperson_filter)
      end
    end

    BALANCE_FILTERS = { "debit" => :owing_us, "credit" => :in_credit }.freeze

    # "Balance" filter: customers who owe us (debit) or whom we owe (credit).
    # Only for those who may open a customer's statement.
    def filter_by_balance(scope)
      @can_filter_balance = invoices_visible?
      @balance_filter = balance_filter_param
      @balance_filter ? scope.public_send(BALANCE_FILTERS.fetch(@balance_filter)) : scope
    end

    def balance_filter_param
      params[:balance] if invoices_visible? && BALANCE_FILTERS.key?(params[:balance])
    end

    def parse_date_param(key)
      params[key].presence&.to_date
    rescue ArgumentError, TypeError, Date::Error
      nil
    end

    # Every row carries orders_count (all time). With an orders date range the
    # list keeps only customers who bought in it, and each row also carries
    # period_orders_count / period_spent_cents for that range.
    def with_order_stats(scope)
      selects = ["customers.*", "#{Customer.order_count_sql} AS orders_count"]
      # Invoices exist only with credit sales; restaurants skip the subquery.
      selects << "(#{Customer.last_invoice_date_sql}) AS last_invoice_date" if @show_last_invoice
      selects << "#{Customer.ar_balance_sql} AS balance_due_cents" if @balance_filter
      if @orders_filtered
        period = { from: @orders_from, to: @orders_to }
        selects << "#{Customer.order_count_sql(**period)} AS period_orders_count"
        selects << "#{Customer.order_spend_sql(**period)} AS period_spent_cents"
        scope = scope.where("#{Customer.order_count_sql(**period)} > 0")
      end
      scope.select(*selects)
    end

    # The computed columns sort by their select alias; real columns as before.
    def sorted(scope)
      if COMPUTED_SORTS.include?(@sort) || @sort == "next_follow_up_at"
        # NULLS LAST: customers never invoiced (or with no follow-up date) stay
        # at the bottom either way.
        column = @sort == "next_follow_up_at" ? "customers.next_follow_up_at" : @sort
        scope.order(Arel.sql("#{column} #{@direction} NULLS LAST"), id: :asc)
      else
        scope.order(@sort => @direction, id: :asc)
      end
    end

    COMPUTED_SORTS = %w[orders_count period_orders_count period_spent_cents last_invoice_date balance_due_cents].freeze

    # Joined-date range is inclusive of both days, in the app time zone.
    def joined_scope(scope)
      scope = scope.where(created_at: @joined_from.beginning_of_day..) if @joined_from
      scope = scope.where(created_at: ..@joined_to.end_of_day) if @joined_to
      scope
    end

    def customers_csv(scope)
      credit = Current.company&.feature_enabled?(:ar_credit_sales)
      CSV.generate do |csv|
        header = [
          t("customers.csv.legacy_code"), t("customers.form.name"), t("customers.form.email"),
          t("customers.form.phone"), t("customers.form.phone_secondary"),
          t("customers.csv.default_address"), t("customers.table.loyalty"),
          t("customers.table.orders"), t("customers.table.lifetime_spend"), t("customers.table.joined")
        ]
        header << t("customers.table.last_invoice") if @show_last_invoice
        header << t("customers.follow_up.label") if @show_follow_up
        header += [t("customers.table.period_orders"), t("customers.table.period_spend")] if @orders_filtered
        header += [t("customers.form.customer_type"), t("customers.csv.ar_balance")] if credit
        csv << header

        # `each`, not `find_each`: find_each would drop the user's chosen sort order.
        scope.includes(*[:addresses, (:ar_treasury if credit)].compact).each do |customer|
          default_address = customer.addresses.find(&:is_default?) || customer.addresses.first
          row = [
            customer.legacy_code, customer.name, customer.email, customer.phone, customer.phone_secondary,
            default_address&.address, customer.loyalty_points, customer.orders_count,
            helpers.plain_amount(customer.total_spent_cents), customer.created_at.to_date
          ]
          row << customer.last_invoice_date if @show_last_invoice
          row << customer.next_follow_up_at if @show_follow_up
          if @orders_filtered
            row += [customer.period_orders_count, helpers.plain_amount(customer.period_spent_cents)]
          end
          if credit
            row += [t("customers.form.types.#{customer.customer_type}"),
                    helpers.plain_amount(customer.ar_balance_cents)]
          end
          csv << row
        end
      end
    end

    def parse_index_sort_param
      sort = params[:sort].to_s
      return sort if sort == "orders_count"
      return sort if sort == "last_invoice_date" && Current.company&.feature_enabled?(:ar_credit_sales)
      return sort if sort == "balance_due_cents" && balance_filter_param
      return sort if sort.start_with?("period_") && COMPUTED_SORTS.include?(sort) &&
        (parse_date_param(:orders_from) || parse_date_param(:orders_to))

      Customer::INDEX_SORTABLE_COLUMNS.include?(sort) ? sort : Customer::INDEX_DEFAULT_SORT
    end

    def parse_index_sort_direction_param
      params[:dir].to_s == "asc" ? "asc" : Customer::INDEX_DEFAULT_SORT_DIRECTION
    end

    # Opened from another form's "New customer" link (params[:for]): go back to
    # it with this customer picked. A fixed list, never a URL from the request.
    def after_create_path(customer)
      case params[:for]
      when "credit_note" then new_admin_sales_credit_note_path(customer_id: customer.id)
      when "invoice" then new_admin_sales_customer_invoice_path(customer_id: customer.id)
      else admin_customer_path(customer)
      end
    end

    def customer_params
      permitted = %i[name email phone phone_secondary standing_note]
      permitted << :assigned_user_id if ownership.manages_assignment?
      permitted << :next_follow_up_at if ::Sales::OwnershipScope.applies_to?(Current.company)
      # Commercial / credit fields only when the company runs credit sales.
      if Current.company&.feature_enabled?(:ar_credit_sales)
        permitted += %i[customer_type price_tier_id discount_override_percent
                        credit_warning_limit_pounds credit_hard_limit_pounds credit_terms_days]
      end
      params.require(:customer).permit(
        *permitted,
        addresses_attributes: %i[id label address is_default position _destroy]
      )
    end
  end
end
