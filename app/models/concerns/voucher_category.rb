# frozen_string_literal: true

# A voucher that is the whole record of a cost or an income: money moved now,
# straight to a category, with no expense or income behind it.
#
#   payment to Rent      DR Rent      CR treasury
#   receipt to Catering  DR treasury  CR Catering
#
# It is for that category and nothing else. It settles no document, and names no
# system party: payroll counts every voucher to an employee as money paid to
# them, and a supplier's or partner's money belongs on their own account. Who it
# was paid to is the typed `counterparty`; what it was for is `notes`.
#
# The branch is the one its entry is booked on. Only these vouchers have one:
# paying a document moves money between company-wide accounts, and the document
# already carries the branch.
#
# The rules are checked when a voucher is written or recategorised, never on
# other saves: a category setting changed since must not stop it being voided.
module VoucherCategory
  extend ActiveSupport::Concern

  RULED_COLUMNS = %w[expense_category_id income_category_id location_id party_type party_id
                     direction purpose notes].freeze

  included do
    belongs_to :expense_category, optional: true
    belongs_to :income_category, optional: true
    belongs_to :location, optional: true

    scope :direct, -> { where.not(expense_category_id: nil).or(where.not(income_category_id: nil)) }

    # A branch filter value: a location id, or JournalEntry::COMPANY_WIDE for
    # the vouchers that belong to no branch.
    scope :for_location, ->(location_id) {
      location_id == JournalEntry::COMPANY_WIDE ? where(location_id: nil) : where(location_id: location_id)
    }

    validate :category_rules, if: -> { new_record? || (changed & RULED_COLUMNS).any? }
  end

  def category = expense_category || income_category

  def category=(record)
    self.expense_category = record.is_a?(ExpenseCategory) ? record : nil
    self.income_category = record.is_a?(IncomeCategory) ? record : nil
  end

  def direct? = expense_category_id.present? || income_category_id.present?

  # The category, the branch and the notes can be put right on the voucher: no
  # money moves, only where it is counted. The entry is written again. Amount,
  # date and treasury are what the document is, so those are voided and reissued.
  def correct!(category:, location_id:, notes:)
    assign_attributes(category: category, location_id: location_id.presence, notes: notes)
    # Without a category it would quietly become money on account.
    if category.nil?
      errors.add(:base, I18n.t("accounting.vouchers.errors.pick_category"))
      raise ActiveRecord::RecordInvalid, self
    end

    transaction do
      save!
      Accounting::JournalEntryService.record_voucher!(self)
      Accounting::TreasuryLedgerService.describe_voucher!(self)
    end
    self
  end

  private

  def category_rules
    unless direct?
      errors.add(:location_id, :present) if location_id.present?
      return
    end

    check_category
    errors.add(:base, I18n.t("accounting.vouchers.errors.category_no_party")) if party_type.present?
    errors.add(:notes, :blank) if notes.blank?
    check_branch
  end

  # `category` is tenant scoped, so another company's reads as nil here.
  def check_category
    wrong_side = payment? ? income_category_id.present? : expense_category_id.present?
    return unless wrong_side || category.nil? || category.company_id != company_id ||
                  category.system_managed? || purpose != Voucher::SETTLEMENT

    errors.add(:base, I18n.t("accounting.vouchers.errors.category_invalid"))
  end

  # Checked unscoped, as on an expense: the tenant scope hides another company's
  # location, so `location` would read nil and let the id through.
  def check_branch
    if location_id.blank?
      errors.add(:location_id, :required_by_category) if category&.requires_location?
    elsif !::Location.unscoped.exists?(id: location_id, company_id: company_id)
      errors.add(:location_id, :invalid)
    end
  end
end
