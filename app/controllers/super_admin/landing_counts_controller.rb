# frozen_string_literal: true

module SuperAdmin
  # Which ad brings WhatsApp conversations: landing page opens and WhatsApp taps
  # per page and source over a period.
  class LandingCountsController < BaseController
    PERIODS = [7, 30, 90].freeze

    def index
      @days = PERIODS.include?(params[:days].to_i) ? params[:days].to_i : 30
      @rows = LandingCount.where(counted_on: (LandingCount.today - (@days - 1))..)
                          .group(:page, :source)
                          .pluck(:page, :source, Arel.sql("SUM(visits)"), Arel.sql("SUM(whatsapp_clicks)"))
                          .sort_by { |page, source, visits, clicks| [-clicks, -visits, page, source] }
    end
  end
end
