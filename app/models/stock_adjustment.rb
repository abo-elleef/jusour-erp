# frozen_string_literal: true

class StockAdjustment < ApplicationRecord
  include UnitReferenced

  belongs_to :ingredient
  belongs_to :user
  belongs_to :location, optional: true
  belongs_to :stock_batch, optional: true
  belongs_to :stock_transfer, optional: true
  belongs_to :vendor_credit_note, optional: true
  # The document behind the movement when no dedicated column holds it: an
  # Order, CustomerInvoice, CreditNote, ManufacturingRun, StockTake,
  # VendorInvoice (reversals, which have no batch), the other Ingredient of a
  # consolidation, or the Location whose stock was cleared.
  belongs_to :source, polymorphic: true, optional: true
  references_unit :unit, column: :unit_id

  ADJUSTMENT_TYPES = %w[
    delivery vendor_invoice vendor_credit_note manual_add manual_remove
    waste_spoilage waste_prep waste_overproduction
    cycle_count_correction clear_all_stock consumption
    production_consumption production_output customer_sale customer_return
    transfer_out transfer_in
    consolidation_out consolidation_in
  ].freeze

  # Set by manual adjust flows so a location-scoped adjustment also maintains the
  # FIFO batch ledger (create a batch on a manual add, deduct FIFO on a removal).
  # Service flows (transfers, receiving, production, consumption) manage their own
  # batches and must leave this false to avoid double-counting.
  attr_accessor :maintain_batches
  # Optional override for the cost stamped on a newly created overage batch when
  # +maintain_batches+ is true. Defaults to the movement's own unit cost.
  attr_accessor :batch_cost_per_unit_cents

  # stock_adjustments carries no company_id of its own, so any query that does
  # not start from an ingredient (the cross-item movements report) has to reach
  # tenancy through the join or it reads across companies.
  scope :for_current_company, -> { joins(:ingredient).merge(Ingredient.all) }
  scope :additions, -> { where(arel_table[:quantity_delta].gt(0)) }
  scope :removals, -> { where(arel_table[:quantity_delta].lt(0)) }
  # Movements by business day, for comparing with sales (which are read by the
  # order's business_date): a row an order wrote (its draw-down, or the undo
  # of it) counts on that order's business day, however late the order was
  # completed; a stock take's correction on the take's business day (a count
  # done after midnight at closing belongs to the day that just ended); every
  # other row on the calendar day it was written.
  scope :on_business_days, ->(from, to) { where("#{business_day_sql} BETWEEN ? AND ?", from.to_date, to.to_date) }
  scope :before_business_day, ->(date) { where("#{business_day_sql} < ?", date.to_date) }

  def self.business_day_sql
    zone = connection.quote(Time.zone.tzinfo.identifier)
    "COALESCE((SELECT o.business_date FROM orders o WHERE stock_adjustments.source_type = 'Order' " \
      "AND o.id = stock_adjustments.source_id), " \
      "(SELECT st.business_date FROM stock_takes st WHERE stock_adjustments.source_type = 'StockTake' " \
      "AND st.id = stock_adjustments.source_id), " \
      "((stock_adjustments.created_at AT TIME ZONE 'UTC') AT TIME ZONE #{zone})::date)"
  end

  validates :quantity_delta, numericality: true
  validate :quantity_delta_not_zero
  validate :ingredient_holds_stock, on: :create
  validates :adjustment_type, inclusion: { in: ADJUSTMENT_TYPES }

  before_create :stamp_unit_cost, if: -> { unit_cost_cents.nil? }
  after_create :update_ingredient_stock
  after_create :sync_location_batches, if: :maintain_batches_for_location?

  private

  # A service item (delivery, a tax line…) is never goods: no path — invoice,
  # transfer, count, sale — may give it a balance.
  def ingredient_holds_stock
    return unless ingredient&.service?

    errors.add(:ingredient, :service_item)
  end

  def quantity_delta_not_zero
    return unless quantity_delta.to_d.zero?

    errors.add(:quantity_delta, "must not be zero")
  end

  # Records what a base unit of this movement was worth when it happened, so
  # valued reports never re-price the past. A movement tied to a batch moves at
  # that batch's cost; otherwise it moves at the location's weighted average.
  # Runs before the after_create batch draw-down, so a removal reads the average
  # it is being taken from. Services that draw batches down themselves before
  # creating the row read the average first and pass unit_cost_cents in.
  def stamp_unit_cost
    self.unit_cost_cents =
      if stock_batch
        stock_batch.cost_per_unit_cents
      elsif !batch_cost_per_unit_cents.nil?
        batch_cost_per_unit_cents
      else
        Inventory::LocationUnitCost.call(ingredient: ingredient, location: location)
      end
  end

  def update_ingredient_stock
    if location_id.present?
      # Adjust the location; its roll-up recomputes the ingredient's global
      # on-hand as the sum of all locations, so the two stay consistent.
      il = IngredientLocation.find_or_initialize_by(ingredient: ingredient, location: location)
      # A location's first stock row starts from the ingredient's reorder and
      # max levels, as transfers and vendor invoices seed theirs.
      if il.new_record?
        il.reorder_threshold = ingredient.reorder_threshold.to_d
        il.max_quantity = ingredient.max_quantity.to_d
      end
      il.quantity_on_hand = il.quantity_on_hand.to_d + quantity_delta.to_d
      il.save!
      update_columns(balance_after: il.quantity_on_hand)
    else
      new_qty = ingredient.quantity_on_hand.to_d + quantity_delta.to_d
      ingredient.update_columns(quantity_on_hand: new_qty)
      update_columns(balance_after: new_qty)
    end
  end

  def maintain_batches_for_location?
    maintain_batches && location_id.present?
  end

  # Keep the location's batch ledger in step with a manual adjustment so the
  # stock is FIFO-costed and transferable. Adds create a batch at the override
  # or the movement's unit cost, so the batch and the movement agree on value,
  # paying back any negative balance first; removals draw down existing
  # batches oldest-first. See Inventory::BatchLedger.
  def sync_location_batches
    if quantity_delta.to_d.positive?
      cost = Inventory::UnitCost.of(batch_cost_per_unit_cents.nil? ? unit_cost_cents : batch_cost_per_unit_cents)
      Inventory::BatchLedger.add(
        ingredient: ingredient,
        location: location,
        quantity: quantity_delta,
        # update_ingredient_stock has already booked this row.
        balance_before: balance_after.to_d - quantity_delta.to_d,
        cost_per_unit_cents: cost,
        received_on: Date.current,
        batch_reference: "ADJ-#{id}"
      )
    else
      Inventory::BatchLedger.draw(Inventory::BatchLedger.batches_at(ingredient, location), quantity_delta.to_d.abs)
    end
  end
end
