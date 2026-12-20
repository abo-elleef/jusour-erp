# frozen_string_literal: true

# When each stage of an order happened, and who marked it. Placed and sent to
# kitchen already have their times (placed_at, kitchen_sent_at).
class AddStageTimesToOrders < ActiveRecord::Migration[7.1]
  STAGES = %w[prep_started ready picked_up delivered completed].freeze

  def up
    STAGES.each do |stage|
      add_column :orders, :"#{stage}_at", :datetime
      add_column :orders, :"#{stage}_by_id", :uuid
      add_foreign_key :orders, :users, column: :"#{stage}_by_id", on_delete: :nullify
    end

    # Completing has always been in the audit log. The user on those entries is
    # the order's cashier, not whoever pressed Complete, so only the time is taken.
    execute(<<~SQL)
      UPDATE orders SET completed_at = log.at
      FROM (SELECT record_id, MAX(created_at) AS at FROM audit_log_entries
            WHERE action = 'order.complete' AND record_type = 'Order' GROUP BY record_id) log
      WHERE log.record_id = orders.id
    SQL
  end

  def down
    STAGES.each do |stage|
      remove_foreign_key :orders, column: :"#{stage}_by_id"
      remove_column :orders, :"#{stage}_by_id"
      remove_column :orders, :"#{stage}_at"
    end
  end
end
