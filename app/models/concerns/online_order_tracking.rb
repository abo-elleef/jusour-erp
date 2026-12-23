# frozen_string_literal: true

# What a customer's order page shows once the branch has accepted the order:
#
#   delivery: preparing -> on_the_way -> delivered
#   pickup:   preparing -> ready
#
# Every step is one the staff really marked (OrderStages); nothing moves on by
# the clock alone. When nobody marks a step the page stays where it is, and says
# the order is late once the promised time has passed.
#
# Only for branches that switched it on (Location#online_tracking_enabled).
# Elsewhere there is no step, and the page follows the order just until the
# branch decides.
module OnlineOrderTracking
  extend ActiveSupport::Concern

  STEPS = {
    "delivery" => %w[confirming preparing on_the_way delivered],
    "pickup" => %w[confirming preparing ready]
  }.freeze
  # How long after the promised time (or after accepting, with none) the page
  # keeps following an order nobody finished marking. Later than this "preparing"
  # is surely wrong, so the page goes back to plain "Confirmed".
  FOLLOW_FOR = 3.hours

  # nil when there is no step to show: switched off, refused, cancelled, expired,
  # or given up on.
  def tracking_step(now = Time.current)
    return unless location.online_tracking_enabled?

    case customer_status
    when "pending" then "confirming"
    when "accepted" then accepted_step(now)
    end
  end

  def tracking_steps = STEPS.fetch(fulfillment)

  # Past the promised time and still not marked as arrived / ready. An order the
  # cashier completed is never called late: it may well have been handed over
  # without anyone marking it.
  def running_late?(now = Time.current)
    return false unless %w[preparing on_the_way].include?(tracking_step(now))

    promised = expected_between
    promised.present? && now > promised.last && !order.completed?
  end

  # Whether the page should keep asking for news.
  def tracking_live?(now = Time.current)
    return customer_status == "pending" unless location.online_tracking_enabled?

    step = tracking_step(now)
    step.present? && step != "delivered" && (step != "ready" || !order.completed?)
  end

  # Changes whenever the customer's page would look different.
  def tracking_version(now = Time.current)
    [customer_status, tracking_step(now), running_late?(now), tracking_live?(now), order&.order_number].join("|")
  end

  private

  def accepted_step(now)
    return if order.nil?
    return "delivered" if delivery? && order.delivered_at
    return if now > (expected_between&.last || decided_at || created_at) + FOLLOW_FOR
    return order.picked_up_at ? "on_the_way" : "preparing" if delivery?

    order.ready_at ? "ready" : "preparing"
  end
end
