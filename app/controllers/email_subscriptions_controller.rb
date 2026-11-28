# frozen_string_literal: true

# The "stop these emails" link at the bottom of every scheduled email. It works
# signed out: the token is the user's signed id, made for that one email only.
# Opening the link only shows a button, because mail scanners open links on
# their own; the button turns the email off (or back on).
class EmailSubscriptionsController < ApplicationController
  # URL segment => the users column that holds the choice. The column name is
  # also the signed id's purpose (see ApplicationMailer#opt_out_url).
  KINDS = {
    "menu-trends" => "menu_trends_digest",
    "day-summary" => "day_summary_email"
  }.freeze

  skip_before_action :authenticate_user!
  skip_before_action :enforce_subscription!
  before_action :set_user
  layout "legal"

  def show
    @subscribed = @user.public_send(@column)
  end

  def update
    @user.update!(@column => params[:subscribed] == "1")
    redirect_to email_subscription_path(kind: params[:kind], token: params[:token]),
                notice: t(@user.public_send(@column) ? ".resumed" : ".stopped", email: t(".names.#{@column}"))
  end

  private

  def set_user
    @column = KINDS[params[:kind]]
    @user = User.unscoped { User.find_signed(params[:token], purpose: @column) } if @column
    head :not_found unless @user
  end
end
