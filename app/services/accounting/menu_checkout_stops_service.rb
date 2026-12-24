# frozen_string_literal: true

module Accounting
  # Why visits that reached the public menu's checkout sent no order, and how often
  # each refusal was shown (see MenuVisits::CheckoutRecorder). Business days, visits
  # while ordering was open, as in MenuFunnelReportService.
  class MenuCheckoutStopsService
    # reason: [kind, code]; kind is refusal, field, untouched or unrecorded.
    Stop = Struct.new(:kind, :code, :visits, :pickup, :delivery, keyword_init: true)
    # visits it was shown in, how many of those still sent an order, times shown.
    Refusal = Struct.new(:code, :visits, :sent, :times, keyword_init: true)

    def initialize(start_date, end_date, location_id: nil, source: nil)
      @scope = MenuVisit.where(business_date: start_date..end_date, ordering_open: true)
      @scope = @scope.where(location_id: location_id) if location_id
      @scope = @scope.where(source: source) if source
    end

    # Each stopped checkout counts once: under the last refusal shown, else the last
    # field touched. The page always reports pickup or delivery, so a visit without
    # it is from before this was recorded.
    def stops
      counts = @scope.where(furthest_step: MenuVisit::STEPS.index("checkout"))
                     .group(:last_refusal, :last_field, :fulfillment).count
      grouped = counts.group_by { |(refusal, field, fulfillment), _| reason(refusal, field, fulfillment) }
      grouped.map do |(kind, code), part|
        by = part.group_by { |(_, _, fulfillment), _| fulfillment }.transform_values { |rows| rows.sum(&:last) }
        Stop.new(kind: kind, code: code, visits: by.values.sum, pickup: by["pickup"].to_i, delivery: by["delivery"].to_i)
      end.sort_by { |stop| [-stop.visits, stop.kind, stop.code.to_s] }
    end

    def refusals
      sent = MenuVisit::STEPS.index("sent")
      tallies = Hash.new { |hash, code| hash[code] = Refusal.new(code: code, visits: 0, sent: 0, times: 0) }
      @scope.where.not(refusals: {}).pluck(:furthest_step, :refusals).each do |step, shown|
        shown.each do |code, times|
          row = tallies[code]
          row.visits += 1
          row.sent += 1 if step == sent
          row.times += times
        end
      end
      tallies.values.sort_by { |row| [-row.visits, row.code] }
    end

    private

    def reason(refusal, field, fulfillment)
      return ["refusal", refusal] if refusal
      return ["field", field] if field

      [fulfillment ? "untouched" : "unrecorded", nil]
    end
  end
end
