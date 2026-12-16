# frozen_string_literal: true

class CustomerPolicy < ApplicationPolicy
  def index?
    user.can_access_pos? || user.can_access_admin?
  end

  def show?
    user.can_access_pos? || user.can_access_admin?
  end

  def new?
    create?
  end

  def create?
    user.can_access_pos? || user.can_access_admin?
  end

  def edit?
    update?
  end

  # A deleted customer is restored first, then edited.
  def update?
    user.can_access_admin? && !(record.is_a?(Customer) && record.deleted?)
  end

  def update_contact?
    user.can_access_pos? || user.can_access_admin?
  end

  # The everyday delete: out of the lists, history kept, restorable.
  def destroy?
    user.can?("customers:delete")
  end

  def restore?
    destroy?
  end

  def destroy_permanently?
    user.can?("customers:destroy")
  end

  # The Deleted tab on the customers list.
  def view_deleted?
    restore? || destroy_permanently?
  end

  # Stops (or lets again) a customer place self-orders from the public menu.
  def block?
    user.can?("customers:manage")
  end

  def unblock?
    block?
  end
end
