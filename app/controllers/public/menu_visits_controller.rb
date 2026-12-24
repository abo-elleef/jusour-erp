# frozen_string_literal: true

module Public
  # The public menu telling us how far a visitor got (menu_visit_controller.js).
  # Sent by the page's script rather than counted when the page is served, so
  # crawlers and link previews stay out.
  class MenuVisitsController < ApplicationController
    include PublicMenuScoped
    include MenuVisitor

    # A menu left open past its session must still count; nothing here acts for a user.
    skip_forgery_protection
    before_action :set_location

    # "sent" is not accepted here: the order itself records it.
    BROWSER_STEPS = (MenuVisit::STEPS - %w[sent]).freeze

    def create
      step = params[:step].to_s
      return head :unprocessable_content unless BROWSER_STEPS.include?(step)

      record_menu_visit(@location, step: step, source: MenuVisits::Source.call(
        tag: params[:tag], referrer: params[:referrer], user_agent: request.user_agent, own_host: request.host
      ))
      head :no_content
    end

    # The checkout's last field, pickup or delivery, and refusals the page showed
    # itself. The server's own refusals are recorded where the order is sent.
    def checkout
      refusal = params[:refusal].to_s.presence_in(MenuVisit::BROWSER_REFUSALS)
      record_menu_checkout(@location, fulfillment: params[:fulfillment].to_s, field: params[:field].to_s, refusal: refusal)
      head :no_content
    end
  end
end
