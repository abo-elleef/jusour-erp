# frozen_string_literal: true

class CustomerPolicy < ApplicationPolicy
  def index?
    user.can_access_pos? || user.can_access_admin?
  end

  def show?
    user.can_access_pos? || user.can_access_admin?
  end

  # The CSV export carries every customer's contact details, so it is tied to
  # the owner role on purpose: no permission can grant it to anyone else.
  def export?
    owner?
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

  # Merging duplicates takes customers out of the lists and can change whose
  # they are, so it needs both the right to delete and to set the salesperson.
  def merge?
    return false if record.is_a?(Customer) && (record.deleted? || record.merged?)

    user.can?("customers:delete") && ::Sales::OwnershipScope.for(user).manages_assignment?
  end

  # Stops (or lets again) a customer place self-orders from the public menu.
  def block?
    user.can?("customers:manage")
  end

  def unblock?
    block?
  end
end
