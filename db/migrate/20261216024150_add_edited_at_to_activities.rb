# frozen_string_literal: true

# When a rep last corrected a logged activity; NULL = never edited. What
# changed is in the audits table (see TimelineActivity).
class AddEditedAtToActivities < ActiveRecord::Migration[7.1]
  def change
    add_column :lead_activities, :edited_at, :datetime
    add_column :customer_activities, :edited_at, :datetime
  end
end
