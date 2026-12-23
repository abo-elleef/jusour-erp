# frozen_string_literal: true

require "csv"

module Admin
  module Accounting
    class ExpensesController < BaseController
      include PaymentStatusList

      before_action :set_expense, only: %i[show edit update destroy]

      def show
        authorize @expense
        @je = JournalEntry.for_source(@expense).includes(:lines).first
        @audits = @expense.audits.includes(:user).reorder(version: :desc)
      end

      def index
        parse_date_range(default_start: Date.current.beginning_of_month)
        # The records and the vouchers paid straight to a category, in one list.
        scope = ExpenseMovement.includes(:expense_category, :user, :treasury, :location, :voucher)
        scope = scope.where(is_auto_generated: false) if params[:manual_only] == "1"
        scope = scope.where(expense_category_id: params[:category_id]) if params[:category_id].present?
        scope = scope.where(treasury_id: params[:treasury_id]) if params[:treasury_id].present?
        scope = scope.for_location(params[:location_id]) if params[:location_id].present?
        @search = params[:search].to_s.strip
        scope = scope.search_text(@search) if @search.present?
        scope = narrow_to_payment_tab(scope)
        totals_scope = scope.unscope(:includes)
        @total_active_cents  = totals_scope.sum(:amount_cents)
        @system_cents        = totals_scope.where(is_auto_generated: true).sum(:amount_cents)
        @custom_cents        = totals_scope.where(is_auto_generated: false).sum(:amount_cents)

        ordered = sort_movements(scope)

        # CSV exports the whole filtered set, not the page on screen — an export
        # that silently stopped at 50 rows would be worse than none.
        if request.format.csv?
          return send_data expenses_csv(ordered),
            filename: "expenses-#{@start_date}-#{@end_date}.csv",
            type: "text/csv; charset=utf-8"
        end

        @pagy, @expenses = pagy(:offset, ordered, limit: 50)
        flag_voided_vouchers(@expenses)
        reconcile_with_ledger(ExpenseMovement)
        @category = ExpenseCategory.find_by(id: params[:category_id]) if params[:category_id].present?
        # Filter list: AR/AP ledgers never hold an expense or income.
        @treasuries = Treasury.active.payable.visible_to(current_user).ordered
      end

      def new
        @expense = Expense.new(expense_date: Date.current, user: current_user, treasury: Treasury.default_treasury)
        authorize @expense
        @categories = ExpenseCategory.manual.ordered
        @treasuries = Treasury.active.payable.visible_to(current_user).ordered
        @party_options = ::Accounting::PartyOptions.for_select
      end

      def create
        @expense = Expense.new(expense_params.merge(user: current_user, is_auto_generated: false))
        authorize @expense

        if @expense.save
          redirect_to admin_accounting_expenses_path, notice: t("flash.accounting.expense_recorded")
        else
          @categories = ExpenseCategory.manual.ordered
          @treasuries = Treasury.active.payable.visible_to(current_user).ordered
          @party_options = ::Accounting::PartyOptions.for_select
          render :new, status: :unprocessable_entity
        end
      end

      def edit
        authorize @expense
        @categories = ExpenseCategory.manual.ordered
        @treasuries = Treasury.active.payable.visible_to(current_user).ordered
        @party_options = ::Accounting::PartyOptions.for_select
      end

      def update
        authorize @expense
        if @expense.update(expense_params)
          redirect_to admin_accounting_expenses_path, notice: t("flash.accounting.expense_updated")
        else
          @categories = ExpenseCategory.manual.ordered
          @treasuries = Treasury.active.payable.visible_to(current_user).ordered
          @party_options = ::Accounting::PartyOptions.for_select
          render :edit, status: :unprocessable_entity
        end
      end

      # Deleting removes the row, its treasury movement and its journal entry, so
      # the P&L and the cash flow both stop reporting it. This is the only way to
      # undo a expense: reversal used to be the alternative and is gone, because a
      # reversal left the original on the books and the two reports then had to be
      # read together to see that nothing had really happened.
      def destroy
        authorize @expense

        # Captured before the row goes: an audit entry for a deletion that does not
        # say what was deleted is barely an audit at all, and nothing else survives.
        snapshot = {
          description:  @expense.description,
          amount_cents: @expense.amount_cents,
          date:         @expense.expense_date,
          category:     @expense.expense_category&.name,
          treasury:     @expense.treasury&.name
        }

        @expense.destroy!
        AuditLogEntry.record!(action: "expense.destroy", record: @expense, user: current_user,
                              changes_snapshot: snapshot)

        redirect_to admin_accounting_expenses_path, notice: t("flash.accounting.expense_deleted")
      rescue ArgumentError => e
        redirect_to admin_accounting_expenses_path, alert: e.message
      end

      private

      # Every column an accountant needs to reconcile outside the system. Every
      # row here is live: an undone record is deleted, not flagged, so there is
      # no longer a state the totals leave out.
      def expenses_csv(scope)
        CSV.generate do |csv|
          csv << [
            t("accounting.shared.start"), t("accounting.shared.category"),
            t("accounting.shared.description"), t("accounting.shared.amount"),
            t("accounting.shared.treasury"), t("accounting.shared.branch"), t("accounting.shared.reference_number"),
            t("accounting.shared.recorded_by"), t("accounting.export.source"),
            t("accounting.shared.status"), t("accounting.shared.outstanding"),
            t("accounting.expenses.party"), t("accounting.shared.days_open")
          ]
          scope.find_each do |record|
            csv << [
              record.expense_date,
              record.expense_category&.name,
              record.description,
              helpers.plain_money(record.amount_cents),
              record.paying_treasury&.name,
              record.location&.name || t("accounting.shared.whole_company"),
              record.reference_number,
              record.user&.name,
              record.is_auto_generated? ? t("accounting.shared.auto") : t("accounting.export.manual"),
              payment_status_label(record),
              helpers.plain_money(record.outstanding_cents),
              helpers.party_label(record.party),
              days_open(record)
            ]
          end
        end
      end

      def set_expense
        @expense = Expense.find(params[:id])
      end

      def expense_params
        params.require(:expense).permit(
          :expense_category_id, :treasury_id, :description, :amount_pounds, :expense_date,
          :recurrence, :reference_number, :receipt_image, :party_selection, :location_id
        )
      end
    end
  end
end
