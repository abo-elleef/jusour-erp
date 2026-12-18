# frozen_string_literal: true

module Locations
  # Closing a location for good: everything it holds, past records included,
  # moves to another location and the emptied one is deleted. One transaction —
  # either all of it moves or nothing changes. It cannot be undone, and past
  # branch reports then show the moved records under the other location.
  #
  #   Locations::Merge.new(source:, target:, by: user).call  # => counts moved
  #
  # What is not simply re-pointed:
  # - stock adds up per item, batches are drawn down where one side was negative
  #   (Inventory::BatchLedger: batches always hold max(0, balance)), and the
  #   running balances on the movements are replayed;
  # - an order whose number the target already used that day takes the next one;
  # - two cost-of-sales rows, or two wallet statements, for one day become one;
  # - printers, registers and offers move switched off, so the target's kitchen
  #   does not start printing to, or pricing by, the closed branch's setup;
  # - the source's menu availability, delivery areas and online payment methods
  #   are its own settings and go with it; the target keeps its own.
  class Merge
    class Error < StandardError; end

    # Rows that point at a location as their polymorphic source (a day's sales
    # entry, its cost row, a stock clear-out).
    SOURCE_LINKS = [
      [JournalEntry, :source_record], [Expense, :source_record], [Income, :source_record],
      [TreasuryTransaction, :source_record], [StockAdjustment, :source]
    ].freeze
    UNFINISHED_TRANSFERS = (%w[draft] + StockTransfer::IN_PROGRESS_STATUSES).freeze
    UNFINISHED_STOREFRONT = %w[pending_review awaiting_payment payment_failed needs_attention].freeze

    attr_reader :source, :target, :by, :moved

    def initialize(source:, target:, by:)
      @source = source
      @target = target
      @by = by
      @moved = {}
    end

    def call
      ActiveRecord::Base.transaction do
        # Always the same order, so two merges cannot wait on each other.
        [source, target].compact.sort_by(&:id).each(&:lock!)
        reason = refusal
        raise Error, reason if reason

        renumber_clashing_orders
        join_daily_cost_rows
        join_wallet_closes
        move_stock
        move_history
        move_setup
        move_access
        delete_source!
        AuditLogEntry.record!(action: "location.merge", record: target, user: by,
                              changes_snapshot: { "merged_location" => source.name,
                                                  "merged_location_id" => source.id, "moved" => moved })
      end
      moved
    rescue ActiveRecord::InvalidForeignKey
      # Something was recorded at the source between the move and the delete.
      raise Error, text(:changed)
    end

    # Why these two cannot be merged, in words, or nil when they can.
    def refusal
      return text(:target_required) if target.nil?
      return text(:same) if target.id == source.id
      return text(:target_required) if target.company_id != source.company_id
      return text(:target_inactive) unless target.active?
      return text(:needs_branch) if !target.branch? && sold_here?

      key, = blockers.find { |_, scope| scope.exists? }
      text(key) if key
    end

    # Each item with stock at the source: what the target holds now, what
    # arrives and what it ends with.
    def stock_preview
      have = IngredientLocation.where(location_id: target.id).pluck(:ingredient_id, :quantity_on_hand).to_h
      IngredientLocation.where(location_id: source.id).where.not(quantity_on_hand: 0)
                        .includes(:ingredient).sort_by { |row| row.ingredient.name }.map do |row|
        now = have[row.ingredient_id].to_d
        { ingredient: row.ingredient, now: now, arriving: row.quantity_on_hand, after: now + row.quantity_on_hand }
      end
    end

    private

    def text(key)
      I18n.t("admin.locations.merge.refused.#{key}")
    end

    def sold_here?
      Order.unscoped.exists?(location_id: source.id) || CashDrawerSession.unscoped.exists?(location_id: source.id)
    end

    # Work in progress is finished where it started: half of it would otherwise
    # happen at one location and half at the other.
    def blockers
      id = source.id
      transfers = StockTransfer.unscoped.where(status: UNFINISHED_TRANSFERS)
      {
        open_drawer: CashDrawerSession.unscoped.where(location_id: id, status: "open"),
        open_orders: Order.unscoped.where(location_id: id).not_finalized,
        online_requests: OnlineOrderRequest.unscoped.where(location_id: id, status: "pending"),
        storefront_requests: StorefrontOrderRequest.unscoped.where(location_id: id, status: UNFINISHED_STOREFRONT),
        open_transfers: transfers.where(from_location_id: id).or(transfers.where(to_location_id: id))
          .or(transfers.where(id: StockTransferLine.unscoped.where(source_location_id: id).select(:stock_transfer_id))),
        open_stock_take: StockTake.unscoped.where(location_id: id, status: StockTake::ACTIVE_STATUSES)
      }
    end

    def renumber_clashing_orders
      clashing = Order.unscoped.where(location_id: source.id).where.not(order_number: nil).where.not(business_date: nil)
        .where("EXISTS (SELECT 1 FROM orders o WHERE o.location_id = :target AND o.company_id = orders.company_id " \
               "AND o.business_date = orders.business_date AND o.order_number = orders.order_number)", target: target.id)
        .order(:business_date, :placed_at, :created_at).to_a
      last = Hash.new do |hash, date|
        hash[date] = Order.unscoped.where(location_id: [source.id, target.id], business_date: date)
          .where("order_number ~ '^[0-9]+$'").maximum(Arel.sql("order_number::integer")).to_i
      end
      clashing.each { |order| order.update_columns(order_number: (last[order.business_date] += 1).to_s) }
      moved["renumbered_orders"] = clashing.size
    end

    # DailyCogsService keeps one row per branch-day and updates only that one, so
    # a second row would be counted twice for good.
    def join_daily_cost_rows
      rows = Expense.unscoped.where(source_record_type: "Location", is_auto_generated: true)
      rows.where(source_record_id: source.id).find_each do |row|
        twin = rows.find_by(source_record_id: target.id, expense_date: row.expense_date,
                            expense_category_id: row.expense_category_id)
        next if twin.nil?

        twin.update!(amount_cents: twin.amount_cents + row.amount_cents)
        row.destroy!
      end
    end

    def join_wallet_closes
      DigitalWalletDayClose.unscoped.where(location_id: source.id).find_each do |row|
        twin = DigitalWalletDayClose.unscoped.find_by(location_id: target.id, business_date: row.business_date)
        next if twin.nil?

        twin.update!(instapay_statement_cents: twin.instapay_statement_cents + row.instapay_statement_cents,
                     vodafone_cash_statement_cents: twin.vodafone_cash_statement_cents + row.vodafone_cash_statement_cents,
                     notes: [twin.notes, row.notes].compact_blank.join("\n").presence)
        row.destroy!
      end
    end

    def move_stock
      touched = StockAdjustment.unscoped.where(location_id: source.id).distinct.pluck(:ingredient_id)
      overdrawn = {}
      rows = IngredientLocation.where(location_id: source.id).order(:ingredient_id).lock.to_a
      rows.each do |row|
        twin = IngredientLocation.lock.find_by(location_id: target.id, ingredient_id: row.ingredient_id)
        if twin.nil?
          row.update!(location: target)
          next
        end

        arriving = row.quantity_on_hand
        before = twin.quantity_on_hand
        extra = [arriving, 0].max + [before, 0].max - [arriving + before, 0].max
        overdrawn[row.ingredient] = extra if extra.positive?
        row.destroy!
        twin.update!(quantity_on_hand: before + arriving)
      end
      StockBatch.unscoped.where(location_id: source.id).update_all(location_id: target.id)
      overdrawn.each { |ingredient, extra| Inventory::BatchLedger.draw(Inventory::BatchLedger.batches_at(ingredient, target), extra) }
      moved["stock_adjustments"] = StockAdjustment.unscoped.where(location_id: source.id).update_all(location_id: target.id)
      replay_balances(touched)
      moved["stock_items"] = rows.size
    end

    # Each movement's running balance, worked back from what the target now holds.
    def replay_balances(ingredient_ids)
      return if ingredient_ids.empty?

      StockAdjustment.connection.execute(StockAdjustment.sanitize_sql_array([<<~SQL.squish, { target: target.id, ids: ingredient_ids }]))
        UPDATE stock_adjustments SET balance_after = replay.balance
        FROM (
          SELECT sa.id, il.quantity_on_hand - COALESCE(SUM(sa.quantity_delta) OVER (
                   PARTITION BY sa.ingredient_id ORDER BY sa.created_at, sa.id
                   ROWS BETWEEN 1 FOLLOWING AND UNBOUNDED FOLLOWING), 0) AS balance
          FROM stock_adjustments sa
          JOIN ingredient_locations il ON il.ingredient_id = sa.ingredient_id AND il.location_id = sa.location_id
          WHERE sa.location_id = :target AND sa.ingredient_id IN (:ids)
        ) replay
        WHERE stock_adjustments.id = replay.id
      SQL
    end

    def move_history
      (Location::HISTORY_ASSOCIATIONS + %i[leads menu_visits supplied_ingredients]).each do |name|
        reflection = Location.reflect_on_association(name)
        count = reflection.klass.unscoped.where(reflection.foreign_key => source.id)
                          .update_all(reflection.foreign_key => target.id)
        moved[name.to_s] = moved[name.to_s].to_i + count
      end
      SOURCE_LINKS.each do |model, link|
        model.unscoped.where("#{link}_type" => "Location", "#{link}_id" => source.id).update_all("#{link}_id" => target.id)
      end
    end

    def move_setup
      Workstation.unscoped.where(location_id: source.id).find_each do |workstation|
        name = workstation.name
        name = "#{name} (#{source.name})" if Workstation.unscoped.exists?(location_id: target.id, name: name)
        workstation.update_columns(location_id: target.id, name: name, active: false)
      end
      Printer.unscoped.where(location_id: source.id).update_all(location_id: target.id, active: false, is_default: false)
      [MenuPromo, CheapestFreeOffer].each do |model|
        model.unscoped.where(location_id: source.id).update_all(location_id: target.id, active: false)
      end
      # A day already on the target's calendar stays the target's; an open one
      # cannot join the target's own open day.
      days = LocationOperatingDay.unscoped.where(location_id: source.id)
      days.where(closed_at: nil).update_all(closed_at: Time.current, closed_by_id: by&.id)
      days.where.not(business_date: LocationOperatingDay.unscoped.where(location_id: target.id).select(:business_date))
          .update_all(location_id: target.id)
      move_template_defaults
    end

    # A template cannot send from a location to itself: the end that would
    # repeat the other is left blank.
    def move_template_defaults
      StockTransferTemplate.unscoped.where(default_from_location_id: source.id)
        .or(StockTransferTemplate.unscoped.where(default_to_location_id: source.id)).find_each do |template|
        from = template.default_from_location_id
        to = template.default_to_location_id
        new_from = from == source.id ? target.id : from
        new_to = to == source.id ? target.id : to
        if new_from == new_to
          from == source.id ? new_from = nil : new_to = nil
        end
        template.update_columns(default_from_location_id: new_from, default_to_location_id: new_to)
      end
    end

    # Staff and items limited to the source follow it; those already at the
    # target keep the one link they have.
    def move_access
      { UserLocation => :user_id, IngredientLocationAccess => :ingredient_id }.each do |model, key|
        model.where(location_id: source.id)
             .where.not(key => model.where(location_id: target.id).select(key))
             .update_all(location_id: target.id)
      end
    end

    # Location's own delete guard still stands: anything missed stops it here
    # and the whole move rolls back.
    def delete_source!
      fresh = Location.unscoped.find(source.id)
      raise Error, text(:changed) unless fresh.destroy
    end
  end
end
