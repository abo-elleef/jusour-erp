# frozen_string_literal: true

module Admin
  module Sales
    # The distributor's sales funnel — prospects tracked from first contact
    # through to converting into a real Customer (see Lead#convert!) or dropping
    # out (Lead#mark_lost!). Gated on its own `leads` feature + `leads:*`
    # permissions rather than BaseController's ar_credit_sales/customers:manage,
    # since a company could reasonably want a pipeline without full credit sales.
    class LeadsController < Admin::BaseController
      include DueFollowUpFilter

      TAB_FRAME = "lead_tab"
      TABS = %w[details activity history].freeze

      before_action { require_feature!(:leads) }
      before_action :require_leads_view
      before_action :require_leads_manage, only: %i[new create edit update destroy convert mark_lost]
      before_action :set_lead, only: %i[show edit update destroy convert mark_lost]

      def index
        @stage = params[:stage].presence_in(Lead::STAGES)
        @due_today, @due_overdue = due_follow_up_switches
        @assigned_user_id = params[:assigned_user_id].presence
        @sort = params[:sort].presence_in(Lead::INDEX_SORTABLE_COLUMNS) || Lead::INDEX_DEFAULT_SORT
        @direction = params[:dir].presence_in(%w[asc desc]) || Lead::INDEX_DEFAULT_SORT_DIRECTION

        base = ownership.leads
        base = base.where(location_id: current_user.accessible_location_ids) unless current_user.all_locations?
        base = base.where(assigned_user_id: @assigned_user_id) if @assigned_user_id
        @search = params[:search].to_s.strip.presence
        base = search_leads(base, @search) if @search

        # Tab/checkbox counts always reflect the location/assignee filter but not
        # the stage/due-only selection itself, so switching them doesn't look like
        # data vanished.
        @all_count = base.count
        @due_today_count = filter_due_follow_ups(base, today: true, overdue: false).count
        @due_overdue_count = filter_due_follow_ups(base, today: false, overdue: true).count
        @stage_counts = base.group(:stage).count

        scope = base.includes(:assigned_user, :location)
        scope = scope.where(stage: @stage) if @stage
        # Independent of stage — "due for follow-up" is a date condition, not a
        # pipeline status, so it can narrow whichever stage (or "All") is active.
        # Same open-leads rule as the counts beside the switches and the morning
        # notification (Lead.due_for_follow_up).
        scope = filter_due_follow_ups(scope, today: @due_today, overdue: @due_overdue)
        scope = apply_sort(scope)

        @pagy, @leads = pagy(:offset, scope, limit: 50)
        @assignable_users = assignable_users
      end

      # Header plus tabs, like the customer page. The active tab (?tab=) renders
      # with the page; a tab click asks for the same URL inside TAB_FRAME.
      def show
        @tabs = TABS
        @tab = params[:tab].presence_in(TABS) || TABS.first
        @activities_count = @lead.lead_activities.count
        load_activity_tab if @tab == "activity"

        # The admin layout is set explicitly and would override turbo-rails'
        # bare frame layout.
        render "tab", layout: "turbo_rails/frame" if turbo_frame_request_id == TAB_FRAME
      end

      def new
        @lead = Lead.new(assigned_user_id: current_user.id, next_follow_up_at: ::Lead.first_follow_up_date)
        load_form_data
      end

      def create
        attrs = lead_params
        # A new lead may start at any open stage; converted/lost only happen
        # through Lead#convert!/#mark_lost!.
        attrs.delete(:stage) unless open_stage?(attrs[:stage])
        @lead = Lead.new(attrs)
        @lead.created_by = current_user
        @lead.assigned_user = current_user if ownership.limited?

        if @lead.save
          redirect_to admin_sales_lead_path(@lead), notice: t("sales.leads.flash.created")
        else
          load_form_data
          render :new, status: :unprocessable_entity
        end
      end

      def edit
        load_form_data
      end

      # Stage and assignment are plain fields on this same form (not separate
      # actions) for a simpler single-form edit experience, but still go through
      # Lead#change_stage!/#reassign! rather than a bare attribute write, so the
      # friendly timeline entry (see LeadActivity) keeps happening either way.
      def update
        attrs = lead_params
        new_stage = attrs.delete(:stage)
        new_assigned_user_id = attrs.delete(:assigned_user_id)

        Lead.transaction do
          if @lead.update(attrs)
            apply_stage_change!(new_stage)
            apply_reassignment!(new_assigned_user_id)
          else
            raise ActiveRecord::Rollback
          end
        end

        if @lead.errors.empty?
          redirect_to admin_sales_lead_path(@lead), notice: t("sales.leads.flash.updated")
        else
          load_form_data
          render :edit, status: :unprocessable_entity
        end
      end

      def destroy
        @lead.destroy
        redirect_to admin_sales_leads_path, notice: t("sales.leads.flash.deleted")
      end

      def convert
        customer = @lead.convert!(by: current_user, customer_type: params[:customer_type].presence || "regular")
        redirect_to new_admin_sales_customer_invoice_path(customer_id: customer.id),
          notice: t("sales.leads.flash.converted", name: customer.name)
      rescue ActiveRecord::RecordInvalid => e
        redirect_to admin_sales_lead_path(@lead), alert: t("sales.leads.flash.convert_failed", error: e.message)
      end

      def mark_lost
        @lead.mark_lost!(by: current_user, lost_reason: params[:lost_reason], lost_reason_note: params[:lost_reason_note])
        redirect_to admin_sales_lead_path(@lead), notice: t("sales.leads.flash.marked_lost")
      rescue ActiveRecord::RecordInvalid => e
        redirect_to admin_sales_lead_path(@lead), alert: e.message
      end

      private

      def load_activity_tab
        # LeadActivity.new (not @lead.lead_activities.build) so this unsaved form
        # object doesn't get cached into @lead.lead_activities' in-memory target —
        # the timeline below iterates that same association and would otherwise
        # render this blank, unvalidated record alongside the real ones.
        @activity = LeadActivity.new(lead: @lead, next_follow_up_on: ::LeadActivity.suggested_next_follow_up(@lead))
        @timeline = @lead.lead_activities.includes(:user, :lead, comments: :user)
      end

      def apply_stage_change!(new_stage)
        return if new_stage.blank? || new_stage == @lead.stage
        return unless open_stage?(new_stage)

        @lead.change_stage!(new_stage, by: current_user)
      end

      def open_stage?(stage)
        (Lead::STAGES - Lead::TERMINAL_STAGES).include?(stage)
      end

      def apply_reassignment!(new_assigned_user_id)
        return if new_assigned_user_id.blank? || new_assigned_user_id == @lead.assigned_user_id

        new_user = assignable_users.find_by(id: new_assigned_user_id)
        @lead.reassign!(to: new_user, by: current_user) if new_user
      end

      # Someone else's lead is a 404 for a rep (Sales::OwnershipScope).
      def set_lead
        @lead = ownership.leads.find(params[:id])
      end

      def ownership
        @ownership ||= ::Sales::OwnershipScope.for(current_user)
      end

      def load_form_data
        @locations = Location.active.ordered.where(id: current_user.accessible_location_ids)
        @assignable_users = assignable_users
      end

      # A rep limited to their own leads can only keep a lead on themselves;
      # handing leads around is a manager's job.
      def assignable_users
        users = User.where(company_id: Current.company.id).active.order(:name)
        ownership.limited? ? users.where(id: current_user.id) : users
      end

      # Name, email or either phone; a phone matches with or without spaces
      # and dashes. Counts on the page follow the search too.
      def search_leads(scope, term)
        like = "%#{ActiveRecord::Base.sanitize_sql_like(term)}%"
        digits = term.gsub(/\D/, "")
        conditions = ["leads.name ILIKE :like", "leads.email ILIKE :like"]
        if digits.length >= 3
          conditions << "regexp_replace(COALESCE(leads.phone, ''), '\\D', '', 'g') LIKE :digits"
          conditions << "regexp_replace(COALESCE(leads.phone_secondary, ''), '\\D', '', 'g') LIKE :digits"
        end
        scope.where(conditions.join(" OR "), like: like, digits: "%#{digits}%")
      end

      def apply_sort(scope)
        if @sort == "assigned_user"
          scope.left_joins(:assigned_user).order("users.name #{@direction}")
        else
          scope.order(@sort => @direction)
        end
      end

      def require_leads_view
        return if current_user.can?("leads:view")

        flash[:alert] = t("flash.access_denied")
        redirect_to admin_root_path
      end

      def require_leads_manage
        return if current_user.can?("leads:manage")

        flash[:alert] = t("flash.access_denied")
        redirect_to admin_sales_leads_path
      end

      def lead_params
        params.require(:lead).permit(
          :name, :phone, :phone_secondary, :email, :source, :location_id,
          :assigned_user_id, :stage, :next_follow_up_at, :notes, :address
        )
      end
    end
  end
end
