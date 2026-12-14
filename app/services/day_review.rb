# frozen_string_literal: true

# Day Review (مراجعة اليوم): everything that happened in one business day, for
# an admin to read the next morning. A lobby of doors (one per area, figures
# only) under a "Needs attention" strip; each door opens in place.
#
# Which day a record belongs to:
# - branch operations (POS orders, drawers) use the branch's business day
#   (orders.business_date, cash_drawer_sessions.session_date);
# - back-office documents use their document date, and anything entered during
#   the day but dated another day is listed apart as back-dated.
module DayReview
  # Lobby order. Add new doors here.
  DOORS = [
    Doors::Sales,
    Doors::Cash,
    Doors::Vouchers,
    Doors::Receivables,
    Doors::Payables,
    Doors::Inventory,
    Doors::Staff,
    Doors::Setup
  ].freeze

  def self.doors_for(user, company)
    DOORS.select { |door| door.visible_to?(user, company) }
  end

  def self.find(key)
    DOORS.find { |door| door.key == key.to_s }
  end
end
