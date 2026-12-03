class AddAttendancePaidToUsers < ActiveRecord::Migration[7.1]
  def up
    add_column :users, :attendance_paid, :boolean, null: false, default: true
    # Owners kept a fixed salary under the old hard-coded rule.
    execute "UPDATE users SET attendance_paid = FALSE WHERE role = 'owner'"
  end

  def down
    remove_column :users, :attendance_paid
  end
end
