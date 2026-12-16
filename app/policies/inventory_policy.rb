# frozen_string_literal: true

class InventoryPolicy < ApplicationPolicy
  def index?
    user&.can?("inventory:view")
  end

  def show?
    user&.can?("inventory:view")
  end

  def create?
    user&.can?("inventory:manage")
  end

  def update?
    user&.can?("inventory:manage")
  end

  def destroy?
    user&.can?("inventory:manage")
  end

  # Stock adjustments and consolidating an ingredient's balances.
  def adjust?
    user&.can?("inventory:adjust_stock")
  end

  # Every write to a stock transfer or a transfer template.
  def transfer?
    user&.can?("inventory:transfer_stock")
  end

  # ── Products, one small permission per kind of change ─────────────
  # Create a product, variants included. Whoever adds one fills in its details
  # on that form; changing them later is edit_products?.
  def add_products?
    user&.can?("inventory:add_products")
  end

  # Edit an existing product's details (name, code, category, branches…).
  def edit_products?
    user&.can?("inventory:edit_products")
  end

  def delete_products?
    user&.can?("inventory:delete_products")
  end

  def edit_units?
    user&.can?("inventory:edit_units")
  end

  def edit_levels?
    user&.can?("inventory:edit_levels")
  end

  def view_costs?
    user&.can?("inventory:view_costs")
  end

  # Nobody changes a figure they are not allowed to see.
  def edit_costs?
    view_costs? && user.can?("inventory:edit_costs")
  end

  def view_prices?
    user&.can?("inventory:view_prices")
  end

  def edit_prices?
    view_prices? && user.can?("inventory:edit_prices")
  end

  # The product's edit page opens for anyone who may change something on it;
  # it shows, and the controller accepts, only the fields they may change.
  def open_product_form?
    edit_products? || edit_units? || edit_levels? || edit_costs? || edit_prices?
  end

  # Writing to the rest of the inventory setup: suppliers, supplier links,
  # categories and the units list. Reading stays on inventory:view.
  def manage_settings?
    user&.can?("inventory:settings")
  end

  # Owner-only, deliberately not a permission key: copying a transfer reproduces
  # someone else's request wholesale, and we want that kept to the account owner
  # rather than delegable through the role editor.
  def duplicate?
    user&.owner?
  end

  def complete?
    user&.can?("inventory:manage")
  end

  # Owner-only, and deliberately not a permission key. Marking an invoice
  # historical asserts that money already left for it — it settles a balance
  # without any cash movement to audit against, so it stays with the account
  # owner rather than being delegable through the role editor. Same reasoning as
  # `duplicate?` above.
  def mark_invoice_historical?
    user&.owner?
  end

  # Owner-only for the same reason: voiding a confirmed credit note reopens the
  # invoice it settled and moves the supplier's AP balance and stock back.
  def void_confirmed_vendor_credit_note?
    user&.owner?
  end

  def reverse_vendor_invoice_payment?
    user&.can?("inventory:finance")
  end
end
