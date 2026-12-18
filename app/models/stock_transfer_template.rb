# frozen_string_literal: true

class StockTransferTemplate < ApplicationRecord
  include Tenantable

  # A transfer that was never submitted, or was called off, is not a use.
  UNUSED_TRANSFER_STATUSES = %w[draft cancelled].freeze

  belongs_to :default_from_location, class_name: "Location", optional: true
  belongs_to :default_to_location, class_name: "Location", optional: true
  has_many :stock_transfer_template_lines, -> { order(:position, :created_at) },
           dependent: :destroy, inverse_of: :stock_transfer_template
  has_many :ingredients, through: :stock_transfer_template_lines
  # Deleting a template leaves its transfers alone; the database clears the link.
  has_many :stock_transfers

  accepts_nested_attributes_for :stock_transfer_template_lines,
    allow_destroy: true,
    reject_if: proc { |attrs| attrs["ingredient_id"].blank? }

  validates :name, presence: true, uniqueness: { scope: :company_id }
  validate :must_have_lines, if: :active?
  validate :default_locations_must_differ
  validate :default_locations_must_be_active

  scope :active, -> { where(active: true) }
  scope :ordered, -> { order(:position, :name) }

  # By the template's name or by an item on it.
  scope :search, lambda { |query|
    next all if query.blank?

    where("stock_transfer_templates.name ILIKE :q OR EXISTS (SELECT 1 FROM stock_transfer_template_lines l " \
          "JOIN ingredients i ON i.id = l.ingredient_id " \
          "WHERE l.stock_transfer_template_id = stock_transfer_templates.id AND i.name ILIKE :q)",
      q: "%#{sanitize_sql_like(query)}%")
  }
  # Adds lines_count and last_used_on to each row for the list page.
  scope :with_usage, lambda {
    select("stock_transfer_templates.*",
      "(SELECT count(*) FROM stock_transfer_template_lines l " \
      "WHERE l.stock_transfer_template_id = stock_transfer_templates.id) AS lines_count",
      "(#{StockTransfer.unscoped.where(status: StockTransfer::STATUSES - UNUSED_TRANSFER_STATUSES)
            .where("stock_transfers.stock_transfer_template_id = stock_transfer_templates.id")
            .select("max(stock_transfers.transferred_on)").to_sql}) AS last_used_on")
  }

  def self.ransackable_attributes(_auth_object = nil)
    %w[name active position]
  end

  def used_transfers
    stock_transfers.where.not(status: UNUSED_TRANSFER_STATUSES)
  end

  # Deep-copy this template and its lines into a new unsaved record with a unique name.
  def duplicate
    copy = StockTransferTemplate.new(
      name: next_duplicate_name,
      active: active,
      position: position,
      notes: notes,
      default_from_location_id: default_from_location_id,
      default_to_location_id: default_to_location_id
    )
    stock_transfer_template_lines.ordered.each do |line|
      copy.stock_transfer_template_lines.build(
        ingredient_id: line.ingredient_id,
        default_quantity: line.default_quantity,
        unit: line.unit,
        position: line.position
      )
    end
    copy
  end

  private

  def next_duplicate_name
    base = I18n.t("inventory.stock_transfer_templates.copy_name", name: name)
    candidate = base
    n = 2
    while self.class.where(company_id: company_id).exists?(name: candidate)
      candidate = "#{base} #{n}"
      n += 1
    end
    candidate
  end

  def must_have_lines
    return if stock_transfer_template_lines.reject(&:marked_for_destruction?).any?

    errors.add(:base, :needs_lines)
  end

  def default_locations_must_differ
    return if default_from_location_id.blank? || default_to_location_id.blank?
    return unless default_from_location_id == default_to_location_id

    errors.add(:default_to_location_id, :same_as_source)
  end

  def default_locations_must_be_active
    errors.add(:default_from_location_id, :inactive) if default_from_location && !default_from_location.active?
    errors.add(:default_to_location_id, :inactive) if default_to_location && !default_to_location.active?
  end
end
