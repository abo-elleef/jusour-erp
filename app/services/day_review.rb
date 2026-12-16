# frozen_string_literal: true

# Day Review (مراجعة اليوم): everything that happened in one business day, for
# an admin to read the next morning. A lobby of doors (one per area, figures
# only) under a "Needs attention" strip; each door opens in place.
#
# Which day a record belongs to:
# - branch operations (POS orders, drawers) use the branch's business day
#   (orders.business_date, cash_drawer_sessions.session_date);
# - back-office documents use their document date, and anything entered during
#   the day but dated another day is listed apart as back-dated;
# - leads and sales contacts use the calendar day, as Sales > Activities does.
module DayReview
  # Lobby order. Add new doors here.
  DOORS = [
    Doors::Sales,
    Doors::Cash,
    Doors::Vouchers,
    Doors::Receivables,
    Doors::Activities,
    Doors::Leads,
    Doors::Payables,
    Doors::Inventory,
    Doors::Staff,
    Doors::Setup
  ].freeze

  # "Needs attention" in two lists, each in reading order: what may have cost
  # money or stock, then what people changed. Add new flags here.
  FLAG_GROUPS = {
    money: %i[
      count_deficits short_drawers staff_shortages open_drawers open_orders pending_invoices
      back_dated_vouchers voids refunds voided_invoices voided_vouchers staff_vouchers_voided
      voided_vendor_notes transfers_closed_short manual_adjustments over_drawers
    ],
    review: %i[
      staff_access_changes price_changes recipe_changes main_unit_changes edited_orders records_deleted
      leads_lost reversed_runs draft_vendor_invoices back_dated_documents back_dated_adjustments
    ]
  }.freeze
  # Flags whose amount is a loss (drawn red).
  LOSS_FLAGS = %i[count_deficits short_drawers staff_shortages].freeze

  # { group => flags in reading order }, without empty groups. A flag missing
  # from FLAG_GROUPS still shows, at the end of :review.
  def self.group_flags(flags)
    known = FLAG_GROUPS.values.flatten
    FLAG_GROUPS.to_h do |group, keys|
      list = flags.select { |f| keys.include?(f.key) }.sort_by.with_index { |f, i| [keys.index(f.key), i] }
      list += flags.reject { |f| known.include?(f.key) } if group == :review
      [group, list]
    end.reject { |_group, list| list.empty? }
  end

  def self.doors_for(user, company)
    DOORS.select { |door| door.visible_to?(user, company) }
  end

  def self.find(key)
    DOORS.find { |door| door.key == key.to_s }
  end
end
