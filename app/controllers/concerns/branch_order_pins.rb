# frozen_string_literal: true

# The branch's edit-orders and void-orders PINs, checked the same way wherever an
# order is reopened or voided (the register and the admin order page).
module BranchOrderPins
  extend ActiveSupport::Concern

  private

  # nil when the PIN is right and the order may be reopened; otherwise the reason.
  # A branch with add_only_edits_without_pin reopens without it: the PIN is asked
  # at "Update order" instead, and only if something placed was taken off
  # (reduce_pin_error).
  def unlock_error(location)
    return t("flash.pos.unlock.not_unlockable") unless @order.unlockable_for_edit?
    return if location&.add_only_edits_without_pin?
    return t("flash.pos.unlock.pin_not_set") unless location&.edit_orders_pin_configured?
    return t("flash.pos.unlock.pin_locked") if location.edit_orders_pin_locked?
    return if location.verify_edit_orders_pin(params[:pin].to_s.strip)

    location.edit_orders_pin_locked? ? t("flash.pos.unlock.pin_locked") : t("flash.pos.unlock.wrong_pin")
  end

  # nil when the void-orders PIN is right; otherwise the reason it was refused.
  def void_pin_error(location)
    return t("flash.pos.void.pin_not_set") unless location&.void_orders_pin_configured?
    return t("flash.pos.unlock.pin_locked") if location.void_orders_pin_locked?
    return if location.verify_void_orders_pin(params[:pin].to_s.strip)

    location.void_orders_pin_locked? ? t("flash.pos.unlock.pin_locked") : t("flash.pos.unlock.wrong_pin")
  end

  # nil when an update may go through: nothing placed was reduced, the user skips
  # branch PINs (owner, manager), or the edit-orders PIN typed with it is right.
  def reduce_pin_error(order)
    return unless order.edit_reduces_items?
    return if policy(order).skip_branch_pin?

    location = order.location
    return t("flash.pos.unlock.pin_not_set") unless location&.edit_orders_pin_configured?
    return t("flash.pos.unlock.pin_locked") if location.edit_orders_pin_locked?
    return t("flash.pos.reduce_pin.required") if params[:pin].blank?
    return if location.verify_edit_orders_pin(params[:pin].to_s.strip)

    location.edit_orders_pin_locked? ? t("flash.pos.unlock.pin_locked") : t("flash.pos.unlock.wrong_pin")
  end

  # At an add-only branch the placed basket is saved, so the update can tell what
  # was taken off. Reopened with the PIN, there is nothing to compare.
  def unlock!
    baseline = @order.location&.add_only_edits_without_pin? ? @order.edit_basket_snapshot : nil
    @order.update!(unlocked_for_edit_at: Time.current, unlocked_for_edit_by: current_user, edit_baseline: baseline)
    AuditLogEntry.record!(action: baseline ? "order.unlock_edit_add_only" : "order.unlock_edit",
                          record: @order, user: current_user)
  end
end
