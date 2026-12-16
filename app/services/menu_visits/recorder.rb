# frozen_string_literal: true

module MenuVisits
  # Records that a visitor reached a step on a branch's public menu: continues
  # their current visit, or starts a new one after MenuVisit::IDLE_LIMIT without
  # activity. Returns the visit, or nil when it isn't counted (a bot).
  class Recorder
    # Link previews and crawlers that run scripts. "Cubot" is a phone brand.
    BOTS = /(?<!cu)bot|crawl|spider|facebookexternalhit|headless|lighthouse|preview/i

    def self.call(...)
      new(...).call
    end

    def initialize(location:, visitor_id:, step:, source: "direct", user_agent: nil, now: Time.current)
      @location = location
      @visitor_id = visitor_id
      @rank = MenuVisit::STEPS.index(step)
      @source = source
      @user_agent = user_agent.to_s
      @now = now
    end

    def call
      return if @rank.nil? || @user_agent.blank? || @user_agent.match?(BOTS)

      MenuVisit.transaction(requires_new: true) do
        lock_visitor
        visit = current_visit || new_visit
        visit.furthest_step = [visit.furthest_step, @rank].max
        visit.ordering_open ||= @location.accepting_online_orders?(@now)
        visit.last_seen_at = @now
        visit.save!
        visit
      end
    end

    private

    # Two requests from one browser at the same moment must not start two visits.
    def lock_visitor
      key = MenuVisit.connection.quote("menu_visit:#{@location.id}:#{@visitor_id}")
      MenuVisit.connection.execute("SELECT pg_advisory_xact_lock(hashtextextended(#{key}, 0))")
    end

    def current_visit
      MenuVisit.where(location: @location, visitor_id: @visitor_id)
               .where(last_seen_at: (@now - MenuVisit::IDLE_LIMIT)..)
               .order(last_seen_at: :desc).first
    end

    # business_date is the day the visit started on, like an order's. current_date
    # only reads: a visitor must not open a manual branch's day.
    def new_visit
      MenuVisit.new(location: @location, company: @location.company, visitor_id: @visitor_id, source: @source,
                    business_date: BusinessDay.current_date(location: @location), started_at: @now)
    end
  end
end
