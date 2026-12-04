# frozen_string_literal: true

module Admin
  module Accounting
    # Paid-outs on a drawer, from the drawer page (see ::Accounting::DrawerPaidOuts).
    # Added inline on the drawer page; changed on their own small page.
    class CashDrawerPaidOutsController < BaseController
      before_action :set_session
      before_action :set_expense, only: %i[edit update destroy]
      before_action :authorize_paid_outs!

      def create
        result = ::Accounting::DrawerPaidOuts.create(session: @session, by: current_user, attributes: paid_out_params)
        redirect_after(result, notice: t("flash.accounting.drawer_paid_out_added"))
      end

      def edit
        @categories = ::Accounting::DrawerPaidOuts.categories
      end

      def update
        result = ::Accounting::DrawerPaidOuts.update(expense: @expense, by: current_user, attributes: paid_out_params)
        if result.success? || result.error != :invalid
          redirect_after(result, notice: t("flash.accounting.drawer_paid_out_changed"))
        else
          @categories = ::Accounting::DrawerPaidOuts.categories
          render :edit, status: :unprocessable_entity
        end
      end

      def destroy
        result = ::Accounting::DrawerPaidOuts.destroy(expense: @expense, by: current_user)
        redirect_after(result, notice: t("flash.accounting.drawer_paid_out_removed"))
      end

      private

      def set_session
        @session = CashDrawerSession.find(params[:cash_drawer_id])
      end

      def set_expense
        @expense = @session.paid_out_expenses.find(params[:id])
      end

      def authorize_paid_outs!
        authorize @session, :manage_paid_outs?
      rescue Pundit::NotAuthorizedError
        redirect_to admin_accounting_cash_drawer_path(@session), alert: t("flash.accounting.drawer_paid_out_forbidden")
      end

      def paid_out_params
        params.require(:expense).permit(*::Accounting::DrawerPaidOuts::EDITABLE_ATTRIBUTES)
      end

      def redirect_after(result, notice:)
        if result.success?
          redirect_to admin_accounting_cash_drawer_path(@session, anchor: "paid-outs"), notice: notice
        else
          redirect_to admin_accounting_cash_drawer_path(@session, anchor: "paid-outs"), alert: failure_message(result)
        end
      end

      def failure_message(result)
        case result.error
        when :invalid then result.expense.errors.full_messages.to_sentence
        when :payroll_finalized
          t("flash.accounting.drawer_paid_out_payroll_finalized", name: @session.shortage_bearer.name)
        else t("flash.accounting.drawer_paid_out_#{result.error}")
        end
      end
    end
  end
end
