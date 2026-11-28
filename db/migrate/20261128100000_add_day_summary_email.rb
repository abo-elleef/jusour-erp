# frozen_string_literal: true

# The daily summary email (Accounting::DaySummaryJob).
# users.day_summary_email: whether an owner / manager gets it; on by default,
# the link at the bottom of every email turns it off.
# companies.day_summary_sent_on: the last business day already emailed, so the
# scheduler can run often and still send each day once.
class AddDaySummaryEmail < ActiveRecord::Migration[7.1]
  def change
    add_column :users, :day_summary_email, :boolean, null: false, default: true
    add_column :companies, :day_summary_sent_on, :date
  end
end
