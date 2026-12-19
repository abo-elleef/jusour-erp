# frozen_string_literal: true

class StockTake < ApplicationRecord
  include Tenantable

  STATUSES = %w[in_progress completing completed cancelled failed].freeze
  # Location cannot start another take while a count is open or being applied.
  ACTIVE_STATUSES = %w[in_progress completing].freeze

  belongs_to :user
  # A count is scoped to one location. Required for new takes; older takes may
  # predate this (kept optional at the association level so they still save).
  belongs_to :location, optional: true
  # When set, only ingredients this supplier is the main vendor of are included in the count.
  belongs_to :supplier, optional: true
  has_many :stock_take_items, dependent: :destroy

  accepts_nested_attributes_for :stock_take_items

  validates :status, inclusion: { in: STATUSES }
  validates :location, presence: true, on: :create

  scope :recent, -> { order(created_at: :desc) }
  scope :active, -> { where(status: ACTIVE_STATUSES) }

  def active?
    ACTIVE_STATUSES.include?(status)
  end

  # Short label for how the lines were chosen; nil for a plain full count.
  def scope_label
    if items_hand_picked?
      I18n.t("inventory.stock_takes.index.scope_picked")
    elsif with_stock_only?
      I18n.t("inventory.stock_takes.index.scope_with_stock")
    end
  end

  def completable?
    status.in?(%w[in_progress failed])
  end

  # Counted lines that differ from the system and have no reason yet. A take
  # is not applied while any are left.
  def lines_missing_reason
    stock_take_items.includes(:ingredient).select(&:needs_reason?)
  end

  # Counted lines far above the system balance (StockTakeItem#large_count?).
  # A take is not applied with any of these until the user confirms them.
  def lines_with_large_count
    stock_take_items.includes(ingredient: :ingredient_units).select(&:large_count?)
  end
end
