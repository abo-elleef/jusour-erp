# frozen_string_literal: true

module Admin
  class UsersController < BaseController
    include StaffLocationFilter

    before_action :set_user, only: %i[show statement edit update destroy activate create_assigned_treasury]
    before_action :load_drawer_treasuries, only: %i[new create edit update]

    def index
      authorize User
      load_staff_location_filter

      scope = policy_scope(User)
      @q = apply_staff_location_filter(scope).ransack(staff_index_query)
      @sort = parse_index_sort_param
      @sort_direction = parse_index_sort_direction_param
      @role_options = Role.ordered.to_a
      @filtered = ransack_filtered? || @location_filter.present?
      @pagy, @users = pagy(:offset, @q.result.includes(:assigned_role).order(@sort => @sort_direction), limit: 25)
    end

    def new
      @user = User.new(role: "cashier")
      authorize @user
    end

    def create
      @user = User.new(user_params)
      authorize @user

      if @user.save
        redirect_to admin_user_path(@user), notice: t("flash.user.created")
      else
        render :new, status: :unprocessable_entity
      end
    end

    # The page is a shell (the header) plus one Turbo frame that
    # lazily loads the active tab from this same URL. A frame request gets
    # just that tab; anything else gets the shell. Payroll and Statement are
    # money, so they appear only for admin-access users, as before.
    TABS = %w[overview customers payroll attendance statement history].freeze
    FINANCE_TABS = %w[payroll statement].freeze
    CUSTOMER_SORTS = %w[name phone created_at ar_balance].freeze
    TAB_FRAME = "user_tab"

    def show
      authorize @user
      @tabs = visible_tabs
      @tab = requested_tab

      return unless turbo_frame_request_id == TAB_FRAME

      send(:"load_#{@tab}_tab")
      render "tab", layout: "turbo_rails/frame"
    end

    # Printable statement of account for the same date range as the tab.
    def statement
      authorize @user, :show?
      return redirect_to admin_user_path(@user), alert: t("flash.unauthorized") unless current_user.admin_access?

      load_statement
    end

    def edit
      authorize @user
    end

    def update
      authorize @user
      attributes = user_params
      attributes = attributes.except(:password, :password_confirmation) if attributes[:password].blank?

      if @user.update(attributes)
        redirect_to admin_user_path(@user), notice: t("flash.user.updated")
      else
        render :edit, status: :unprocessable_entity
      end
    end

    # Deactivating keeps whatever they still look after (customers, leads,
    # tickets, approvals) with them; their page then flags it until the owner
    # moves it (Users::HandoversController) or retires them instead.
    def destroy
      authorize @user
      @user.deactivate!
      redirect_to admin_users_path, notice: t("flash.user.deactivated")
    end

    def activate
      authorize @user
      @user.activate!
      redirect_to admin_user_path(@user), notice: t("flash.user.activated")
    end

    def create_assigned_treasury
      authorize @user, :update?

      unless current_user.owner? || current_user.accountant?
        return redirect_to admin_user_path(@user), alert: t("flash.unauthorized")
      end

      if @user.assigned_treasury_id.present?
        return redirect_to edit_admin_user_path(@user), alert: t("flash.user.assigned_treasury_exists")
      end

      treasury = Treasury.create_staff_drawer!(user_name: @user.name)
      @user.update!(assigned_treasury: treasury)
      redirect_to edit_admin_user_path(@user), notice: t("flash.user.assigned_treasury_created", name: treasury.name)
    rescue ActiveRecord::RecordInvalid => e
      redirect_to edit_admin_user_path(@user), alert: e.record.errors.full_messages.to_sentence
    end

    private

    def set_user
      @user = User.find(params[:id])
    end

    def load_drawer_treasuries
      @drawer_treasuries = Treasury.active.cash_drawers.ordered.to_a
      # Keep the user's current treasury in the list even when it is no longer
      # a cash drawer (allowed in distribution), so the select shows it as it
      # is instead of silently pre-picking another drawer.
      current = @user&.assigned_treasury
      @drawer_treasuries.unshift(current) if current && @drawer_treasuries.exclude?(current)
    end

    def visible_tabs
      tabs = current_user.admin_access? ? TABS : TABS - FINANCE_TABS
      tabs -= %w[customers] unless customers_tab?
      tabs -= %w[attendance] unless attendance_tab?
      tabs
    end

    # Who changed which day, and when: same trust level as the grid's per-day
    # "View history".
    def attendance_tab?
      Current.company&.feature_enabled?(:attendance) &&
        current_user.admin_access? && current_user.can?("attendance:audit")
    end

    # Customers assigned to this staff member as their salesperson. Only the
    # distribution sales area assigns customers, so restaurants never see it.
    def customers_tab?
      ::Sales::OwnershipScope.applies_to?(Current.company) && policy(Customer).index?
    end

    # Links from payroll pages (attendance, monthly payroll, the payroll
    # actions' redirects) carry payroll_month but no tab; they mean Payroll.
    def requested_tab
      tab = params[:tab].presence
      tab ||= "payroll" if params[:payroll_month].present?
      @tabs.include?(tab) ? tab : @tabs.first
    end

    def load_overview_tab; end

    def load_payroll_tab
      @payroll_month = parse_payroll_month
      @payroll_sort = parse_payroll_sort_param
      @payroll_direction = parse_payroll_direction_param
      @payroll_summary = @user.monthly_payroll(@payroll_month, sort: @payroll_sort, direction: @payroll_direction)
      @treasuries = Treasury.active.payable.visible_to(current_user).ordered
      @default_treasury = Treasury.default_treasury
    end

    def load_statement_tab
      load_statement
    end

    # Through the ownership rule, so a rep without sales:see_all opening a
    # colleague's page sees none of that colleague's customers.
    def load_customers_tab
      ownership = ::Sales::OwnershipScope.for(current_user)
      @credit_sales = Current.company.feature_enabled?(:ar_credit_sales)
      @customer_sort = CUSTOMER_SORTS.include?(params[:sort]) ? params[:sort] : "name"
      @customer_sort = "name" if @customer_sort == "ar_balance" && !@credit_sales
      @customer_direction = params[:dir] == "desc" ? "desc" : "asc"
      @customer_search = params[:q].to_s.strip
      @manages_assignment = ownership.manages_assignment?

      scope = ownership.customers(Customer.kept.where(assigned_user_id: @user.id))
      if @customer_search.present?
        scope = scope.ransack(name_or_email_or_phone_or_phone_secondary_or_legacy_code_cont: @customer_search).result
      end
      scope = scope.includes(:ar_treasury) if @credit_sales
      @pagy, @customers = pagy(:offset, sorted_customers(scope), limit: 25)
    end

    def sorted_customers(scope)
      if @customer_sort == "ar_balance"
        scope.left_joins(:ar_treasury)
          .order(Arel.sql("COALESCE(treasuries.balance_cents, 0) #{@customer_direction}"), id: :asc)
      else
        scope.order(@customer_sort => @customer_direction, id: :asc)
      end
    end

    def load_history_tab
      @audits = @user.audits.includes(:user).reorder(version: :desc)
    end

    # This employee's own current account (see User#account_code): months
    # finalized credit it, vouchers paid to them and staff meals debit it,
    # vouchers received from them credit it. Dates are URL params (not the
    # session range the accounting pages share), defaulting to the year so far;
    # a reversed range is swapped rather than shown empty.
    def load_statement
      start_date = statement_date_param(:start_date) || Date.current.beginning_of_year
      end_date = statement_date_param(:end_date) || Date.current
      start_date, end_date = end_date, start_date if start_date > end_date
      @statement = ::Accounting::StaffStatementService.new(@user, from: start_date, to: end_date)
    end

    def statement_date_param(key)
      Date.iso8601(params[key].to_s)
    rescue ArgumentError
      nil
    end

    # One entry per recorded day of the month, newest day first: the status it
    # has now plus every change made to it. Grouped by the day itself, not by
    # when the change was typed, because many days are often entered at once.
    def load_attendance_tab
      @payroll_month = parse_payroll_month
      @attendance_days = @user.staff_attendances.for_month(@payroll_month).order(date: :desc).to_a
      @attendance_changes = AuditLogEntry
        .where(record_type: "StaffAttendance", record_id: @attendance_days.map(&:id))
        .includes(:user).order(created_at: :desc).group_by(&:record_id)
      @attendance_statuses = AttendanceStatus.all.index_by(&:id)
    end

    def parse_index_sort_param
      sort = params[:sort].to_s
      User::INDEX_SORTABLE_COLUMNS.include?(sort) ? sort : User::INDEX_DEFAULT_SORT
    end

    def parse_index_sort_direction_param
      params[:direction].to_s == "desc" ? "desc" : User::INDEX_DEFAULT_SORT_DIRECTION
    end

    def parse_payroll_sort_param
      sort = params[:payroll_sort].to_s
      PayrollAdjustment::SORTABLE_COLUMNS.include?(sort) ? sort : PayrollAdjustment::DEFAULT_SORT
    end

    def parse_payroll_direction_param
      params[:payroll_direction].to_s == "asc" ? "asc" : PayrollAdjustment::DEFAULT_SORT_DIRECTION
    end

    # Active staff by default. Picking "All statuses" sends active_eq="", which
    # keeps the key present and so shows everyone.
    def staff_index_query
      query = params[:q].present? ? params[:q].to_unsafe_h : {}
      query.key?("active_eq") ? query : query.merge("active_eq" => true)
    end

    def ransack_filtered?
      params[:q].present? && params[:q].to_unsafe_h.values.any?(&:present?)
    end

    def user_params
      permitted = %i[name email pin]
      permitted += %i[role_id monthly_salary_pounds balance_deduction_pounds all_locations attendance_paid employment_start_on employment_end_on] if current_user.owner?
      permitted += %i[assigned_treasury_id] if current_user.owner? || current_user.accountant?
      changing_password = action_name == "create" || params.dig(:user, :password).present?
      permitted += %i[password password_confirmation] if changing_password

      permit_args = permitted.dup
      permit_args << { location_ids: [] } if current_user.owner?

      attrs = params.require(:user).permit(*permit_args)
      attrs[:location_ids] = Array(attrs[:location_ids]).reject(&:blank?) if attrs.key?(:location_ids)
      attrs[:role] = sanitize_role(attrs[:role]) if attrs[:role].present?
      attrs.delete(:pin) if attrs[:pin].blank?
      if attrs.key?(:assigned_treasury_id) && attrs[:assigned_treasury_id].blank?
        # Restaurants always keep a drawer (blank = keep / auto-create). In
        # distribution it is optional, so a blank choice on edit clears it.
        clear = action_name == "update" && Current.company&.distribution?
        clear ? attrs[:assigned_treasury_id] = nil : attrs.delete(:assigned_treasury_id)
      end
      attrs
    end

    def sanitize_role(role)
      return role if current_user.owner?

      policy(User).permitted_roles.include?(role) ? role : (@user&.role.presence || "cashier")
    end
  end
end
