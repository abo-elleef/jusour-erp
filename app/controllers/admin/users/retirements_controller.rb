# frozen_string_literal: true

module Admin
  module Users
    # Retire a staff member (distribution only): pick a successor, see what
    # will move to them, confirm. The work is Staff::Retirement.
    class RetirementsController < BaseController
      before_action :set_user
      before_action :load_page

      def new
        @retired_on = Date.current
      end

      def create
        successor = @successors.find_by(id: params[:successor_id])
        @retired_on = parse_date(params[:retired_on]) || Date.current
        ::Staff::Retirement.new(
          user: @user, successor: successor, by: current_user,
          retired_on: @retired_on, note: params[:note]
        ).call
        redirect_to admin_user_path(@user), notice: t("staff.retirement.done", name: @user.name, successor: successor.name)
      rescue ::Staff::Retirement::Error, ActiveRecord::RecordInvalid => e
        @successor_id = params[:successor_id]
        @note = params[:note]
        flash.now[:alert] = e.is_a?(ActiveRecord::RecordInvalid) ? e.record.errors.full_messages.to_sentence : e.message
        render :new, status: :unprocessable_entity
      end

      private

      def set_user
        @user = User.find(params[:user_id])
        authorize @user, :retire?
      end

      def load_page
        @handovers = ::Staff::Retirement.handovers_for(@user)
        @successors = User.active.where.not(id: @user.id).order(:name)
      end

      def parse_date(value)
        Date.iso8601(value.to_s)
      rescue Date::Error
        nil
      end
    end
  end
end
