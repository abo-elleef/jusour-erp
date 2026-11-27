# frozen_string_literal: true

# The link at the bottom of the weekly Menu trends email. It works signed out:
# the token is the owner's signed id, made for this purpose only. Opening the
# link only shows a button, because mail scanners open links on their own; the
# button turns the email off (or back on).
class MenuTrendsDigestSubscriptionsController < ApplicationController
  skip_before_action :authenticate_user!
  skip_before_action :enforce_subscription!
  before_action :set_user
  layout "legal"

  def show; end

  def update
    @user.update!(menu_trends_digest: params[:subscribed] == "1")
    redirect_to menu_trends_digest_subscription_path(token: params[:token]),
                notice: t(@user.menu_trends_digest? ? ".resumed" : ".stopped")
  end

  private

  def set_user
    @user = User.unscoped { User.find_signed(params[:token], purpose: :menu_trends_digest) }
    head :not_found unless @user
  end
end
