# frozen_string_literal: true

class CashDrawerSessionPolicy < ApplicationPolicy
  def show?
    own_session? || admin?
  end

  # The slip is the record of a count, so only a drawer that has been counted has one.
  def print_slip?
    show? && record.counted_cash_cents.present?
  end

  def count?
    own_session? && record.status == "open"
  end

  def reconcile?
    count?
  end

  # Takes a count and its ledger entries back off the books, so it is not for
  # whoever can merely see the drawer.
  def reopen?
    (user.owner? || user.super_manager?) && record.status != "open"
  end

  # Waiving a shortage (and taking the waiver back) is a day-close decision,
  # so it follows that permission. Never on one's own drawer, and not once the
  # bearer's payroll for that month is finalized: the month has already netted
  # the voucher. The *_available? forms leave that last check out, so the page
  # can show the button disabled and say why.
  def waive_shortage?
    waive_shortage_available? && !record.shortage_payroll_finalized?
  end

  def unwaive_shortage?
    unwaive_shortage_available? && !record.shortage_payroll_finalized?
  end

  def waive_shortage_available?
    user.can?("accounting:day_close") && !own_session? &&
      record.status == "reconciled" && record.short? && !record.shortage_waived?
  end

  def unwaive_shortage_available?
    user.can?("accounting:day_close") && !own_session? &&
      record.status == "reconciled" && record.short? && record.shortage_waived?
  end

  # Moving a shortage to another staff member is the accountant's call when
  # reviewing the day. Only a live voucher can move (not a waived shortage),
  # and never on one's own drawer.
  def reassign_shortage?
    user.can?("accounting:reassign_shortage") && !own_session? &&
      record.status == "reconciled" && record.short? && !record.shortage_waived? &&
      record.shortage_voucher_id.present?
  end

  # Paid-outs (Accounting::DrawerPaidOuts). The cashier records their own while
  # the drawer is open — the accountant is often not there when the rent is
  # paid. A day-close user can add one to any open drawer, and to a reconciled
  # one (re-syncing its over/short), but not to their own reconciled drawer.
  def manage_paid_outs?
    return own_session? || user.can?("accounting:day_close") if record.open?

    record.status == "reconciled" && user.can?("accounting:day_close") && !own_session?
  end

  def open_drawer?
    user.can_access_pos?
  end

  class Scope < Scope
    def resolve
      if user.can_access_admin?
        scope.all
      elsif user.can_access_pos?
        scope.where(user_id: user.id)
      else
        scope.none
      end
    end
  end

  private

  def own_session?
    record.user_id == user.id
  end
end
