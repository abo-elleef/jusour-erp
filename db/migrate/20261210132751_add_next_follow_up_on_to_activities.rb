# frozen_string_literal: true

# Keeps, on each logged contact, the follow-up date it set (picked by the rep or
# the cadence default). Until now only the lead's / customer's single current
# next_follow_up_at held it, so the Activities page could not show what was
# agreed at each past contact. Older rows stay NULL: nothing reliable to fill
# them from.
class AddNextFollowUpOnToActivities < ActiveRecord::Migration[7.1]
  def change
    add_column :customer_activities, :next_follow_up_on, :date
    add_column :lead_activities, :next_follow_up_on, :date
    # The Activities page reads a date range across every customer / lead.
    add_index :customer_activities, :occurred_at
    add_index :lead_activities, :occurred_at
  end
end
