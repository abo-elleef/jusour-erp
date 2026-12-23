# frozen_string_literal: true

module OnlineOrders
  # How long an online order should take from the moment the branch accepts it:
  # preparation, plus the area's minutes on the road for a delivery. nil when a
  # part isn't set, so the customer never sees a time that leaves something out.
  class ExpectedTime
    Span = Struct.new(:min, :max)

    def initialize(location)
      # The branch's own preparation time, or the company's.
      @prep = location.online_prep_minutes ||
              CompanySetting.find_by(company_id: location.company_id)&.online_prep_minutes
    end

    def for_pickup
      Span.new(*@prep) if @prep
    end

    def for_area(area)
      return if @prep.nil? || area&.delivery_minutes.nil?

      Span.new(*@prep.map { |minutes| minutes + area.delivery_minutes })
    end
  end
end
