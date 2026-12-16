# frozen_string_literal: true

# The tabs over the customers list: Customers, Deleted and Merged, each with its
# count, and only the ones this user may open. Shared by the list itself and
# the Merged page.
module CustomerListTabs
  extend ActiveSupport::Concern

  private

  # [[key, path, count], ...]; empty when there is nothing but the list itself.
  def customer_list_tabs
    customers = ::Sales::OwnershipScope.for(current_user).customers
    tabs = []
    tabs << [:deleted, admin_customers_path(deleted: 1), customers.deleted.count] if policy(::Customer).view_deleted?
    tabs << [:merged, admin_customers_merged_path, ::Customer.merged_duplicates.count] if policy(::Customer).merge?
    return tabs if tabs.empty?

    [[:kept, admin_customers_path, customers.kept.count], *tabs]
  end
end
