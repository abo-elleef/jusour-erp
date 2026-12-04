# frozen_string_literal: true

module Pos
  # The cashier's paid-outs on their own open drawer (see Accounting::DrawerPaidOuts):
  # cash paid out of the till during the shift, such as the rent. A mistake is
  # fixed by removing it and adding it again.
  class PaidOutsController < ApplicationController
    include PosLocationScoped

    before_action :require_pos_access!
    before_action :set_open_session

    def create
      result = ::Accounting::DrawerPaidOuts.create(session: @open_session, by: current_user, attributes: paid_out_params)
      finish(result, notice: t("flash.accounting.drawer_paid_out_added"))
    end

    def destroy
      expense = @open_session.paid_out_expenses.find(params[:id])
      result = ::Accounting::DrawerPaidOuts.destroy(expense: expense, by: current_user)
      finish(result, notice: t("flash.accounting.drawer_paid_out_removed"))
    end

    private

    def require_pos_access!
      return if current_user&.can_access_pos?

      flash[:alert] = t("flash.pos_access")
      redirect_to root_path
    end

    # Only the cashier's own open drawer, whoever else may manage paid-outs in admin.
    def set_open_session
      @open_session = current_user.open_cash_drawer_session(location: @pos_location)
      return redirect_to(pos_shift_path, alert: t("flash.pos.shift.no_open_drawer")) unless @open_session

      authorize @open_session, :manage_paid_outs?
    end

    def paid_out_params
      params.require(:expense).permit(*::Accounting::DrawerPaidOuts::EDITABLE_ATTRIBUTES)
    end

    def finish(result, notice:)
      if result.success?
        redirect_back fallback_location: pos_shift_path, notice: notice
      else
        message = result.error == :invalid ? result.expense.errors.full_messages.to_sentence : t("flash.accounting.drawer_paid_out_#{result.error}")
        redirect_back fallback_location: pos_shift_path, alert: message
      end
    end
  end
end
