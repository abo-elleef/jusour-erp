# frozen_string_literal: true

# The root address and the public landing pages. At the root, signed-in staff go
# straight to their own area, and so does a device that has signed in before
# (StaffDevice), via the sign-in page. Everyone else gets the general landing
# page, which /welcome always shows. Ads lead to the page of one business type.
class HomeController < ApplicationController
  include StaffDevice

  # Clients named on the landing pages, only with their agreement. `logo` is a
  # file in public/clients; `height` evens out wide and tall logos; `page` is
  # the business page that shows the client.
  Client = Data.define(:key, :name, :logo, :height, :page)
  CLIENTS = [
    Client.new(key: :bazzar, name: "Bazzar Dent", logo: "bazzar-dent.png", height: "h-14", page: "distribution"),
    Client.new(key: :saqr, name: "SAQR Fried Chicken", logo: "saqr.png", height: "h-24", page: "restaurants")
  ].freeze

  skip_before_action :authenticate_user!
  skip_before_action :enforce_subscription!, only: %i[
    welcome distribution restaurants pricing distribution_pricing restaurants_pricing whatsapp
  ]

  layout "landing"

  def index
    if user_signed_in?
      remember_staff_device
      return redirect_to after_sign_in_path_for(current_user)
    end
    return redirect_to new_user_session_path if staff_device?

    show_page "welcome"
  end

  def welcome = show_page("welcome")

  def distribution = show_page("distribution", template: "business")

  def restaurants = show_page("restaurants", template: "business")

  def pricing = show_page("pricing")

  def distribution_pricing = show_page("distribution_pricing", template: "business_pricing")

  def restaurants_pricing = show_page("restaurants_pricing", template: "business_pricing")

  # Every WhatsApp button goes through here, so a tap is counted even without
  # JavaScript, and the message says which page it came from and, on a pricing
  # page, which package was tapped.
  def whatsapp
    page = params.require(:page)
    url = helpers.support_whatsapp_url(text: whatsapp_message(page))
    return redirect_to(public_send("#{page}_path")) unless url

    count(:whatsapp_clicks, page: page, source: LandingCount.source_from(params))
    redirect_to url, allow_other_host: true
  end

  private

  def show_page(page, template: page)
    @page = page
    @business = page.delete_suffix("_pricing").then { |name| name if LandingPlan::ALL.key?(name) }
    # Kept on the page's own links, so a tap is credited to the ad.
    @ad_params = params.permit(:utm_source, :utm_campaign).to_h
    count(:visits, page: page, source: LandingCount.source_from(params))
    render template
  end

  def whatsapp_message(page)
    business = page.delete_suffix("_pricing")
    plan = LandingPlan.find(business, params[:plan]) if page.end_with?("_pricing")
    return t("landing.whatsapp_messages.#{page}") unless plan

    t("landing_pricing.whatsapp_plan.#{business}", plan: t("landing_pricing.#{business}.plans.#{plan.key}.name"))
  end

  # People only: not crawlers, link previews, staff, or pages loaded in advance.
  def count(event, page:, source:)
    return if request.head? || user_signed_in? || staff_device?
    return if request.headers["Sec-Purpose"].to_s.include?("prefetch") || request.headers["X-Sec-Purpose"].present?

    agent = request.user_agent.to_s
    return if agent.blank? || agent.match?(MenuVisits::Recorder::BOTS)

    LandingCount.add!(event, page: page, source: source)
  end

  # Visitors come from Egyptian ads and introductions: Arabic until they choose.
  def resolve_locale
    chosen = params[:locale].present? || session[:locale].present?
    chosen || user_signed_in? ? super : :ar
  end
end
