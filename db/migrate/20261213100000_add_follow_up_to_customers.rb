# frozen_string_literal: true

# Customer follow-ups (Bazzar): the date the assigned rep should next contact
# the customer, and the company's cadence for moving it after each contact.
class AddFollowUpToCustomers < ActiveRecord::Migration[7.1]
  def change
    add_column :customers, :next_follow_up_at, :date
    add_index :customers, %i[company_id assigned_user_id next_follow_up_at],
      name: "index_customers_on_company_rep_follow_up"
    add_column :company_settings, :customer_follow_up_every_days, :integer, default: 30
  end
end
