# frozen_string_literal: true

module Admin
  module Users
    # Move a deactivated staff member's leftover work (customers, leads,
    # tickets, approvals) to one active colleague, without retiring them.
    # The work is Staff::Handover.
    class HandoversController < BaseController
      before_action :set_user
      before_action :load_page

      def new; end

      def create
        successor = @successors.find_by(id: params[:successor_id])
        ::Staff::Handover.new(user: @user, successor: successor, by: current_user).call
        redirect_to admin_user_path(@user), notice: t("staff.handover.done", name: @user.name, successor: successor.name)
      rescue ::Staff::Handover::Error, ActiveRecord::RecordInvalid => e
        @successor_id = params[:successor_id]
        flash.now[:alert] = e.is_a?(ActiveRecord::RecordInvalid) ? e.record.errors.full_messages.to_sentence : e.message
        render :new, status: :unprocessable_entity
      end

      private

      def set_user
        @user = User.find(params[:user_id])
        authorize @user, :hand_over?
      end

      def load_page
        @handovers = ::Staff::Retirement.handovers_for(@user, reason: :handover)
        @successors = User.active.where.not(id: @user.id).order(:name)
      end
    end
  end
end
