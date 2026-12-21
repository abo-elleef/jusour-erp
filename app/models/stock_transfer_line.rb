# frozen_string_literal: true

class StockTransferLine < ApplicationRecord
  include UnitReferenced

  belongs_to :stock_transfer
  belongs_to :ingredient
  references_unit :unit, column: :unit_id
  # Set when the item is dedicated to another central kitchen than the one the
  # transfer names; blank means the transfer's own source. Read #source_location.
  belongs_to :dedicated_source, class_name: "Location", foreign_key: :source_location_id, optional: true
  has_many :stock_transfer_shipment_lines, dependent: :restrict_with_error

  # Requested quantity as typed in `unit`; converted to base on the way in so the
  # transfer engine only ever sees base-unit quantities.
  attr_reader :quantity_requested_input

  # This is a virtual attribute, so assigning it leaves the record "unchanged"
  # and `has_many` autosave skips the child outright — before_validation never
  # runs and the typed quantity is silently dropped. Flagging quantity_requested
  # dirty keeps the record in the autosave set. The conversion itself stays in
  # before_validation, which runs after `unit` has been assigned too, so a line
  # that changes unit and quantity together still converts against the new unit.
  def quantity_requested_input=(value)
    @quantity_requested_input = value
    quantity_requested_will_change! if value.present?
  end

  validates :ingredient_id, uniqueness: { scope: :stock_transfer_id }
  # A draft may hold an ingredient-only row whose quantity isn't typed in yet.
  # Submitting flips the parent out of draft, so this reverts to a strict
  # positive check and the placeholder rows surface as errors.
  validates :quantity_requested, numericality: { greater_than: 0 }, unless: :draft_parent?
  validates :quantity_requested, numericality: { greater_than_or_equal_to: 0 }, if: :draft_parent?
  validates :quantity_sent, numericality: { greater_than_or_equal_to: 0 }
  validates :quantity_received, numericality: { greater_than_or_equal_to: 0 }
  validates :order_limit, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validates :counted_quantity, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validates :position, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :unit_valid_for_ingredient
  # A draft may hold a switched-off item, so the typed quantities aren't lost
  # while an admin enables it. SubmitStockTransferService checks again.
  validate :ingredient_available_at_transfer_locations, unless: :draft_parent?

  before_validation :convert_requested_input
  before_validation :assign_source_location, if: -> { new_record? || will_save_change_to_ingredient_id? }

  scope :ordered, -> { order(:position, :created_at) }

  # Show a base-unit quantity in this line's (fixed) unit.
  def in_line_unit(base_quantity)
    ingredient.from_base(base_quantity.to_d, unit)
  rescue ArgumentError
    # Bad/legacy unit on the line — show the stored base quantity rather than
    # crashing transfer/stock-take show pages.
    base_quantity.to_d
  end

  # Convert a quantity typed in this line's unit back to the base unit.
  def to_base_unit(quantity)
    ingredient.to_base(quantity.to_d, unit)
  end

  # Whether two base quantities read the same on screen. A quantity posted from
  # a page was rounded to 3 places in the line's unit, so an untouched one can
  # differ from the stored figure in the last decimals.
  def same_quantity?(base_quantity, other_base_quantity)
    in_line_unit(base_quantity).round(3) == in_line_unit(other_base_quantity).round(3)
  end

  # Read the stock at each line's source in two queries rather than two per line.
  # For pages that only show lines: the figures are kept, so never use it on
  # lines that stock is about to be moved for.
  def self.preload_source_stock(lines)
    lines = lines.to_a
    at = { ingredient_id: lines.map(&:ingredient_id).uniq, location_id: lines.map { |line| line.source_location.id }.uniq }
    on_hand = IngredientLocation.where(at).pluck(:ingredient_id, :location_id, :quantity_on_hand)
      .to_h { |ingredient_id, location_id, quantity| [[ingredient_id, location_id], quantity] }
    batches = StockBatch.with_stock.where(at).group(:ingredient_id, :location_id).sum(:quantity_remaining)

    lines.each do |line|
      key = [line.ingredient_id, line.source_location.id]
      line.source_stock = { on_hand: on_hand[key].to_d, batches: batches[key].to_d }
    end
  end

  attr_writer :source_stock

  def reload(*)
    @source_stock = nil
    super
  end

  # Where this line's stock is taken from.
  def source_location
    dedicated_source || stock_transfer.from_location
  end

  # Resolved from the item's current rule when the line is written or the
  # request submitted (StockTransfer#resolve_line_sources), then kept: changing
  # the item later must not move a request already sent in.
  def assign_source_location
    return if ingredient.blank? || stock_transfer.blank?

    self.dedicated_source = ingredient.dedicated_source_for(
      from: stock_transfer.from_location, to: stock_transfer.to_location
    )
  end

  def available_at_source
    return @source_stock[:on_hand] if @source_stock

    il = source_location.ingredient_stock(ingredient)
    il&.quantity_on_hand.to_d
  end

  def available_batches_at_source
    return @source_stock[:batches] if @source_stock

    ingredient.stock_batches
      .where(location: source_location)
      .with_stock
      .sum(:quantity_remaining).to_d
  end

  def transferable_quantity_at_source
    [available_at_source, available_batches_at_source].min
  end

  # True when source cannot cover what still needs to be sent. Used for visual
  # warnings even when restrict-to-source is turned off.
  def short_at_source?
    quantity_pending_send.positive? && transferable_quantity_at_source < quantity_pending_send
  end

  # After receipt, unrestricted sends can drive source on-hand below zero.
  # Used by the completed-transfer shortage report (independent of restrict mode).
  def source_on_hand_short?
    available_at_source.negative?
  end

  # Units genuinely still on the road — only shipments that are still in transit.
  # A shipment confirmed short is closed: whatever did not arrive is not travelling,
  # it simply never made it.
  #
  # Summed in Ruby off the loaded association rather than in SQL, so the progress
  # table does not fire a query per line.
  def quantity_open_in_transit
    shipment_lines = stock_transfer_shipment_lines
    # Transfers predating the shipments table carry quantity_sent with no shipment
    # rows at all. With no shipment to inspect there is no way to tell travelling
    # from arrived, so keep the old arithmetic there rather than resurrecting an
    # already-dispatched quantity as still-to-send.
    return [quantity_sent.to_d - quantity_received.to_d, 0].max if shipment_lines.empty?

    shipment_lines.sum do |shipment_line|
      next 0.to_d unless shipment_line.stock_transfer_shipment&.in_transit?

      [shipment_line.quantity_sent.to_d - shipment_line.quantity_received.to_d, 0].max
    end
  end

  # What still has to leave the source to fulfil the request.
  #
  # Measured against what was RECEIVED, not what was dispatched. A shipment
  # confirmed short means those units never arrived, so they still need sending —
  # measuring against quantity_sent left the line looking fully dispatched while the
  # destination had nothing, and the send table rendered no rows at all.
  def quantity_pending_send
    [quantity_requested.to_d - quantity_received.to_d - quantity_open_in_transit, 0].max
  end

  def quantity_in_transit
    quantity_open_in_transit
  end

  def quantity_remaining_to_receive
    quantity_in_transit
  end

  def fulfilled?
    quantity_received.to_d >= quantity_requested.to_d
  end

  def draft_parent?
    stock_transfer&.draft?
  end

  # A draft placeholder: ingredient chosen, quantity still blank.
  def awaiting_quantity?
    quantity_requested.to_d <= 0
  end

  # Suggested request qty in the line unit: limit − counted (never negative).
  def recommended_quantity
    return if order_limit.nil? || counted_quantity.nil?

    [order_limit.to_d - counted_quantity.to_d, 0.to_d].max
  end

  # Names the item and where it is switched off, so whoever hits this can tell
  # an admin exactly what to enable. Nil when the item is allowed at both ends.
  def unavailable_message
    return if ingredient.blank? || stock_transfer.blank?

    ends = [source_location, stock_transfer.to_location]
    return if ends.any?(&:blank?)

    closed = ends.uniq.reject { |location| ingredient.can_access_location?(location) }
    return if closed.empty?

    errors.generate_message(:ingredient_id, :not_available_at_location,
      item: ingredient.name.strip, locations: closed.map { |location| location.name.strip }.to_sentence)
  end

  private

  def convert_requested_input
    return if quantity_requested_input.blank?

    self.quantity_requested = ingredient.to_base(quantity_requested_input, unit)
  end

  def unit_valid_for_ingredient
    return if unit.blank? || ingredient.blank?
    return if ingredient.available_units.include?(unit)

    errors.add(:unit, :invalid)
  end

  def ingredient_available_at_transfer_locations
    message = unavailable_message
    errors.add(:ingredient_id, message) if message
  end
end
