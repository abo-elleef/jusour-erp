# frozen_string_literal: true

# A customer credit note / sales return. Built as a draft, then confirmed (see
# Sales::ConfirmCreditNoteService), which reduces AR and optionally restocks the
# returned goods.
class CreditNote < ApplicationRecord
  include Tenantable

  # historical = a return that happened before this system (see CustomerInvoice).
  # Counted by sales reporting, invisible to the ledger and to stock.
  STATUSES = %w[draft confirmed historical void].freeze

  belongs_to :customer
  belongs_to :user
  belongs_to :location
  belongs_to :customer_invoice, optional: true
  has_many :tickets, dependent: :nullify
  has_many :credit_note_lines, -> { order(:position, :created_at) },
    dependent: :destroy, inverse_of: :credit_note
  # Bundles come back whole: each has its own product lines among
  # credit_note_lines (Sales::CreditNoteBundleLines).
  has_many :credit_note_bundles, -> { order(:position, :created_at) },
    dependent: :destroy, inverse_of: :credit_note

  accepts_nested_attributes_for :credit_note_lines, allow_destroy: true,
    reject_if: proc { |attrs| attrs["ingredient_id"].blank? }
  accepts_nested_attributes_for :credit_note_bundles, allow_destroy: true,
    reject_if: proc { |attrs| attrs["customer_invoice_bundle_id"].blank? }

  monetize :total_cents

  validates :credit_note_date, presence: true
  validates :status, inclusion: { in: STATUSES }
  validates :credit_note_number, presence: true,
    uniqueness: { scope: :company_id, case_sensitive: false }

  before_validation :assign_number, on: :create
  before_validation :sync_bundle_lines, if: :draft?
  validate :returns_match_invoice, if: :draft?
  before_save :recalculate_total

  scope :confirmed, -> { where(status: "confirmed") }
  scope :historical, -> { where(status: "historical") }
  scope :realized, -> { where(status: %w[confirmed historical]) }
  scope :recent, -> { order(credit_note_date: :desc, created_at: :desc) }

  def self.next_number(company: Current.company, year: Date.current.year)
    prefix = "CN-#{year}-"
    return "#{prefix}00001" if company.blank?

    max_seq = unscoped_by_company
      .where(company_id: company.id)
      .where("credit_note_number ~ ?", "^CN-#{year}-[0-9]+$")
      .maximum(Arel.sql("CAST(SUBSTRING(credit_note_number FROM #{prefix.length + 1}) AS INTEGER)"))

    format("%s%05d", prefix, (max_seq || 0) + 1)
  end

  def draft?      = status == "draft"
  def confirmed?  = status == "confirmed"
  def historical? = status == "historical"
  def void?       = status == "void"

  def subtotal_cents
    credit_note_lines.reject(&:marked_for_destruction?).sum(&:line_total_cents)
  end

  private

  def sync_bundle_lines
    Sales::CreditNoteBundleLines.sync(self)
  end

  # Against an invoice: a bundle must come from that invoice, and no more of it
  # than is left to return. A product sold inside a bundle comes back only
  # with its bundle, so on its own no more of it than was sold loose.
  def returns_match_invoice
    bundles = credit_note_bundles.reject(&:marked_for_destruction?)
    return check_loose_returns if bundles.empty?

    if customer_invoice.nil?
      errors.add(:base, :bundle_needs_invoice)
      return
    end

    bundles.group_by(&:customer_invoice_bundle).each do |invoice_bundle, rows|
      next if invoice_bundle.nil?

      if invoice_bundle.customer_invoice_id != customer_invoice_id
        errors.add(:base, :bundle_not_on_invoice, name: invoice_bundle.name)
        next
      end
      left = invoice_bundle.returnable_quantity(except: self)
      asked = rows.sum { |row| row.quantity.to_i }
      errors.add(:base, :bundle_over_returned, name: invoice_bundle.name, count: left) if asked > left
    end
    check_loose_returns
  end

  def check_loose_returns
    return if customer_invoice.nil?

    bundled_ids = customer_invoice.customer_invoice_lines.select(&:bundled?).map(&:ingredient_id).uniq
    loose = credit_note_lines.reject { |l| l.marked_for_destruction? || l.bundled? || !bundled_ids.include?(l.ingredient_id) }
    return if loose.empty?

    loose.group_by(&:ingredient).each do |ingredient, rows|
      sold = customer_invoice.customer_invoice_lines.reject(&:bundled?)
        .select { |l| l.ingredient_id == ingredient.id }.sum(&:base_quantity)
      left = sold - loose_returned_elsewhere(ingredient)
      asked = rows.sum(&:base_quantity)
      next if asked <= left

      if left <= 0
        errors.add(:base, :bundled_product_alone, name: ingredient.name)
      else
        errors.add(:base, :bundled_product_over_loose, name: ingredient.name, count: left.to_s("F").sub(/\.0\z/, ""))
      end
    end
  end

  # The same product returned on its own against this invoice on other credit
  # notes that aren't void, in base units.
  def loose_returned_elsewhere(ingredient)
    scope = CreditNoteLine.joins(:credit_note).includes(:ingredient)
      .where(credit_notes: { customer_invoice_id: customer_invoice_id }, ingredient_id: ingredient.id, credit_note_bundle_id: nil)
      .where.not(credit_notes: { status: "void" })
    scope = scope.where.not(credit_note_id: id) if persisted?
    scope.sum(&:base_quantity)
  end

  def recalculate_total
    self.total_cents = subtotal_cents
  end

  def assign_number
    return if credit_note_number.present?

    self.credit_note_number = self.class.next_number(company: company || Current.company)
  end
end
