# frozen_string_literal: true

# At-risk decisions (Customers > At risk): a rep closes an at-risk client with
# an outcome — will order again, paused, or lost with a reason. Stored as a
# customer activity of type at_risk_decision.
class AddDecisionToCustomerActivities < ActiveRecord::Migration[7.1]
  def change
    add_column :customer_activities, :outcome, :string
    add_column :customer_activities, :lost_reason, :string
    add_index :customer_activities, %i[customer_id activity_type occurred_at],
      name: "index_customer_activities_on_customer_type_occurred"
  end
end
