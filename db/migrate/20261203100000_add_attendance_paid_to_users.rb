class AddAttendancePaidToUsers < ActiveRecord::Migration[7.1]
  def up
    add_column :users, :attendance_paid, :boolean, null: false, default: true
  end

  def down
    remove_column :users, :attendance_paid
  end
end
