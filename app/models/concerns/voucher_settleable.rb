# frozen_string_literal: true

# Shared by Expense and Income: the obligation is recorded here, and the cash is
# moved by a voucher.
#
# Naming a treasury is what says the money moved. An expense paid from the safe
# raises its payment voucher immediately; one with no treasury is on account and
# sits on the accrual account until a voucher settles it. There is deliberately
# no separate "paid" flag that could disagree with the treasury — a record
# naming a safe it was never paid from would be a state nobody could read.
#
# Editing keeps the voucher honest rather than letting it drift: changing the
# amount, the treasury or the date voids the voucher that settled it and issues
# a replacement, adding a treasury raises one, and clearing the treasury voids
# what was there. Nothing is ever destroyed — a voided document stays in the
# book so its number is never reused. A voucher that also settled something else
# is left alone; it is a real document about more than this record.
#
# A record on account is different: its vouchers were issued by a person, for cash
# that really moved. Editing the record never touches them — what is left to pay
# moves instead — so it cannot go below what was already paid, nor name a
# treasury, which would claim the whole amount was paid from there.
module VoucherSettleable
  extend ActiveSupport::Concern

  included do
    # The vouchers that have settled this, and for how much. What is left is what
    # is still owed — the balance sitting on the accrual account.
    has_many :payment_allocations, as: :settles, dependent: :destroy

    validate :keep_payments_on_account, on: :update

    after_commit :create_settling_voucher, on: :create
    after_commit :resync_settling_voucher, on: :update
    after_commit :repost_settling_vouchers, on: :update
    # Prepended so it runs before `dependent: :destroy` tears the allocations
    # down — without them there is no way back to the voucher that paid this.
    before_destroy :destroy_settling_vouchers, prepend: true
  end

  class_methods do
    # Those of `ids` that were paid once, by a voucher since voided, and by
    # nothing after it. They may be mistakes or duplicates nobody deleted, so
    # they are checked before being paid again. Voiding clears the treasury,
    # which the audit trail keeps; older voids left it in place.
    def with_voided_voucher(ids)
      cleared = Audited::Audit.where(auditable_type: name, action: "update")
                              .where("jsonb_typeof(audited_changes->'treasury_id') = 'array'")
                              .where("audited_changes->'treasury_id'->>1 IS NULL")
      rows = where(id: ids, is_auto_generated: false)
             .where("#{table_name}.source_record_type IS DISTINCT FROM 'VendorInvoicePayment'")
             .where.missing(:payment_allocations)
      rows.where.not(treasury_id: nil).or(rows.where(id: cleared.where(auditable_id: ids).select(:auditable_id)))
    end
  end

  def voided_voucher? = self.class.with_voided_voucher(id).exists?

  def settled_on_issue?
    treasury.present?
  end

  def settled_cents
    payment_allocations.sum(:amount_cents)
  end

  def outstanding_cents
    amount_cents - settled_cents
  end

  # Names a treasury, yet nothing paid it: its voucher was voided before voiding
  # cleared the treasury. It is owed like any record on account, and has to go
  # back on account before a voucher pays it, or a later edit would issue a
  # second voucher from the treasury it still names.
  def stranded?
    treasury_id.present? && !is_auto_generated? && !ledger_owned_elsewhere? && payment_allocations.none?
  end

  # The voucher that paid this was voided by hand, so no money moved from the
  # treasury it names: it goes back on account, where a voucher can settle it.
  # Validation is skipped because a setting changed since (a category that now
  # needs a branch) must not stop a void. System-made records keep their
  # treasury; they follow the document that wrote them.
  def put_back_on_account!
    return if treasury_id.blank? || is_auto_generated?

    self.treasury = nil
    save!(validate: false)
  end

  private

  def keep_payments_on_account
    return if treasury_id_in_database.present?
    return unless will_save_change_to_amount_cents? || will_save_change_to_treasury_id?

    paid = settled_cents
    return unless paid.positive?

    if treasury_id.present?
      errors.add(:base, I18n.t("accounting.vouchers.errors.already_paid_by_voucher"))
    end
    return unless amount_cents.to_i < paid

    errors.add(:base, I18n.t("accounting.vouchers.errors.below_paid",
                             amount: ApplicationController.helpers.format_amount(paid)))
  end

  # Implemented by the including model.
  def voucher_direction    = raise(NotImplementedError)
  def settlement_date      = raise(NotImplementedError)
  def settlement_date_changed? = raise(NotImplementedError)

  def create_settling_voucher
    return unless settled_on_issue?
    return if ledger_owned_elsewhere?
    return if payment_allocations.any?

    raise_voucher!
  end

  # Records whose entry belongs to another service never had a voucher to keep
  # in step. Overridden where that is possible; false everywhere else.
  def ledger_owned_elsewhere? = false

  def resync_settling_voucher
    return if ledger_owned_elsewhere?
    return unless saved_change_to_amount_cents? ||
                  saved_change_to_treasury_id? ||
                  settlement_date_changed?
    # On account before and after: whatever paid it is somebody's own document.
    return if treasury_id.blank? && treasury_id_before_last_save.blank?

    # Void and reissue, rather than destroy and reissue. The voided document
    # stays in the book, marked, pointing at the one that replaced it: the
    # number it used is never handed out again, and the hole it leaves in the
    # sequence is explained by something a person can open.
    superseded = sole_settling_voucher
    superseded&.void!(reason: :superseded)

    issued = (raise_voucher! if settled_on_issue?)
    superseded&.update!(replaced_by: issued) if issued
  end

  # A voucher clears the account its record was booked on, and that account is
  # the record's party's. Moving the record to another party moves the far side
  # of every voucher that paid it: the same document, the same cash, only the
  # entry is written again. A voucher just reissued by the resync above is
  # posted twice to the same end.
  def repost_settling_vouchers
    return if ledger_owned_elsewhere?
    return unless saved_change_to_party_type? || saved_change_to_party_id?

    voucher_ids = payment_allocations.where(payment_type: "Voucher").select(:payment_id)
    Voucher.active.posting.where(id: voucher_ids).find_each do |voucher|
      Accounting::JournalEntryService.record_voucher!(voucher)
    end
  end

  def raise_voucher!
    Accounting::RecordVoucherService.new(
      direction: voucher_direction, treasury: treasury, user: user,
      amount_cents: amount_cents, voucher_date: settlement_date,
      allocations: [{ settles: self, amount_cents: amount_cents }],
      notes: description, company: company
    ).call
  end

  # The voucher raised for this record and nothing else. A voucher that also
  # settled other things is somebody's real document and is left untouched.
  def sole_settling_voucher
    voucher_ids = payment_allocations.where(payment_type: "Voucher").select(:payment_id)
    Voucher.where(id: voucher_ids).where(backfilled_at: nil).find do |voucher|
      voucher.payment_allocations.where.not(settles: self).none?
    end
  end

  # Deleting takes back the money paid for it, by voiding the voucher that paid
  # it — the document stays in the book. A voucher that also settled something
  # else is left alone; it is a real document about more than this record.
  def destroy_settling_vouchers
    voucher_ids = payment_allocations.where(payment_type: "Voucher").select(:payment_id)
    Voucher.where(id: voucher_ids).find_each do |voucher|
      voucher.void!(reason: :source_removed) if voucher.payment_allocations.where.not(settles: self).none?
    end
  end
end
