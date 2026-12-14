# frozen_string_literal: true

# The two follow-up switches beside the Customers and Leads titles: "due
# today" (?due_today=1) and "overdue" (?due_overdue=1). Each narrows on its
# own; both on is every due row (Model.due_for_follow_up). The older
# ?due_only=1 — still in past notifications and the by-rep report — turns
# both on.
module DueFollowUpFilter
  extend ActiveSupport::Concern

  private

  def due_follow_up_switches
    cast = ->(value) { ActiveModel::Type::Boolean.new.cast(value) || false }
    both = cast.call(params[:due_only])
    [both || cast.call(params[:due_today]), both || cast.call(params[:due_overdue])]
  end

  # scope's model must define due_for_follow_up (Customer, Lead).
  def filter_due_follow_ups(scope, today:, overdue:)
    return scope unless today || overdue
    return scope.due_for_follow_up if today && overdue

    scope.due_for_follow_up.where(next_follow_up_at: today ? Date.current : ...Date.current)
  end
end
