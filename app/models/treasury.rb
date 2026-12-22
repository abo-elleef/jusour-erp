# frozen_string_literal: true

class Treasury < ApplicationRecord
  include Tenantable
  include Accountable

  # Setup changes (Day Review). The running balance moves with every voucher and
  # the AP/AR/courier ledger treasuries are made by the system, so neither is audited.
  audited associated_with: :company, except: %i[balance_cents company_id updated_at],
          unless: :ledger_treasury?

  TYPES = %w[cash_drawer bank safe petty_cash mobile_wallet other supplier_ap customer_ar shipping_company_ar].freeze

  # System-managed ledger treasuries that must not be picked as normal cash sources.
  LEDGER_TYPES = %w[supplier_ap customer_ar shipping_company_ar].freeze

  # Where each treasury_type's account codes start. Also read by
  # AccountListService, JournalEntriesController and ChartOfAccountsService —
  # though now that account_code is persisted, they mostly don't need to.
  TREASURY_TYPE_BASE = {
    "cash_drawer"        => 1000,
    "bank"               => 1100,
    "safe"               => 1200,
    "petty_cash"         => 1300,
    "mobile_wallet"      => 1400,
    "other"              => 1500,
    "customer_ar"        => 1150,
    # Carved into the same 1100 block as customer_ar (1150) — 1160/1170 are
    # taken by the fixed SALES_CLEARING/OTHER_RECEIVABLES system accounts.
    "shipping_company_ar" => 1180,
    "supplier_ap"        => 2000
  }.freeze

  has_many :treasury_transactions, dependent: :destroy
  has_many :expenses, dependent: :restrict_with_error
  has_many :incomes, dependent: :restrict_with_error
  has_many :payroll_advances, dependent: :restrict_with_error
  has_many :payroll_snapshots, dependent: :restrict_with_error
  has_many :cash_drawer_sessions, dependent: :restrict_with_error
  has_many :assigned_users, class_name: "User", foreign_key: :assigned_treasury_id,
    dependent: :restrict_with_error, inverse_of: :assigned_treasury
  has_many :outgoing_transfers, class_name: "TreasuryTransfer", foreign_key: :from_treasury_id, dependent: :restrict_with_error
  has_many :incoming_transfers, class_name: "TreasuryTransfer", foreign_key: :to_treasury_id, dependent: :restrict_with_error
  belongs_to :supplier, optional: true
  belongs_to :customer, optional: true
  belongs_to :shipping_company, optional: true

  include MoneyInputs

  monetize :balance_cents
  monetize :opening_balance_cents

  money_input :opening_balance_cents

  validates :name, presence: true, uniqueness: { scope: :company_id }
  validates :treasury_type, presence: true, inclusion: { in: TYPES }
  validates :account_code, presence: true, uniqueness: { scope: :company_id }

  before_validation :assign_account_code, on: :create

  # Supplier AP ledgers are system-managed; never let their type be reassigned.
  before_update :lock_supplier_ap_type

  scope :active, -> { where(active: true) }
  scope :ordered, -> { order(:position, :name) }

  # This treasury's transactions, each carrying running_balance_cents: the
  # opening balance plus every row up to and including it, in date order
  # (occurred_on, then created_at, then id — TreasuryTransaction::LEDGER_ORDER).
  #
  # Use this instead of balance_after_cents for display. balance_after_cents is
  # the balance at the moment a row was entered, so a back-dated row carries
  # today's balance and every row after its date misses it.
  #
  # The window runs over all of this treasury's rows before any filter, so a
  # date range or a page still starts from the right balance. Chain where /
  # order / includes / pagination onto the result as usual.
  def transactions_with_running_balance
    running = TreasuryTransaction.sanitize_sql_array([
      "? + SUM(treasury_transactions.amount_cents) OVER (ORDER BY #{TreasuryTransaction::LEDGER_ORDER_SQL}) AS running_balance_cents",
      opening_balance_cents.to_i
    ])
    windowed = treasury_transactions.unscope(:order).select("treasury_transactions.*", running)
    TreasuryTransaction.from(windowed, :treasury_transactions)
  end
  scope :cash_drawers, -> { where(treasury_type: "cash_drawer") }
  scope :safes, -> { where(treasury_type: %w[safe petty_cash]) }
  # Exclude system-managed ledger treasuries (AP/AR) from normal cash-flow selections
  scope :payable, -> { where.not(treasury_type: LEDGER_TYPES) }
  scope :supplier_ap, -> { where(treasury_type: "supplier_ap") }
  scope :customer_ar, -> { where(treasury_type: "customer_ar") }
  # Restricted (owner/manager-only) treasuries are hidden from everyone else.
  scope :visible_to, ->(user) { (user&.owner? || user&.manager?) ? all : where(restricted: false) }

  def self.default_treasury
    active.find_by(is_default: true) || active.ordered.first
  end

  # The treasury a cashier carries their opening float out of. A safe is the usual
  # home for it; fall back to the company default so opening a drawer never fails
  # for want of a source.
  def self.float_source
    active.where(treasury_type: "safe").ordered.first || default_treasury
  end

  def self.create_staff_drawer!(user_name:, company: nil)
    company ||= Current.company
    raise ArgumentError, "company is required" if company.blank?

    base_name = I18n.t("staff.form.drawer_name", name: user_name)
    name = base_name
    suffix = 2
    while unscoped.exists?(company_id: company.id, name: name)
      name = "#{base_name} (#{suffix})"
      suffix += 1
    end

    unscoped.create!(
      company: company,
      name: name,
      treasury_type: "cash_drawer",
      restricted: false,
      active: true,
      opening_balance_cents: 0,
      balance_cents: 0
    )
  end

  def self.ransackable_attributes(_auth_object = nil)
    %w[name treasury_type active is_default position balance_cents]
  end

  def self.ransackable_associations(_auth_object = nil)
    []
  end

  def supplier_ap?
    treasury_type == "supplier_ap"
  end

  # Turns a stored amount into the one shown. A supplier's payable is stored
  # positive = we owe, and shown debit minus credit like the general ledger.
  # Display only: never store or calculate with it.
  def self.display_sign(treasury_type) = treasury_type == "supplier_ap" ? -1 : 1
  def display_sign = self.class.display_sign(treasury_type)

  def apply_balance_delta!(delta_cents)
    update!(balance_cents: balance_cents + delta_cents)
  end

  # Accountable — account_code is a real, persisted column (like Loan/Partner/
  # *Category's), assigned once at creation and never recomputed. It used to be
  # derived live from base + sibling ordinal, which could silently shift for an
  # existing treasury if a new sibling was created ahead of it in sort order;
  # persisting it the same way the other Accountables already did removes that.
  def account_name = name

  def account_type
    treasury_type == "supplier_ap" ? "liability" : "asset"
  end

  def normal_balance
    account_type == "liability" ? :credit : :debit
  end

  def account_treasury_id = id


  def ledger_treasury?
    LEDGER_TYPES.include?(treasury_type)
  end
  private

  # Stable per-company-per-type account code, assigned once at creation and
  # never changed — same pattern as Loan/Partner/ExpenseCategory/IncomeCategory.
  #
  # Candidate is base + however many of this type already exist, so codes stay
  # clustered by type in the common case. But uniqueness is company-wide, not
  # per-type (two bases only ~30 apart, e.g. customer_ar 1150 and
  # shipping_company_ar 1180), so a company with enough of one type can reach
  # into the next type's range — found 2026-10-14 when a company with 36
  # customer_ar treasuries (up to 1186) collided with the first
  # shipping_company_ar (1181). Walk forward from the candidate to the next
  # code nothing else in the company holds, instead of trusting the per-type
  # max is free company-wide.
  def assign_account_code
    return if account_code.present?

    base = TREASURY_TYPE_BASE.fetch(treasury_type, 1500)
    last = self.class.unscoped.where(company_id: company_id, treasury_type: treasury_type)
                     .maximum(:account_code)
    candidate = (last || base) + 1
    candidate += 1 while self.class.unscoped.where(company_id: company_id).exists?(account_code: candidate)
    self.account_code = candidate
  end

  def lock_supplier_ap_type
    self.treasury_type = treasury_type_was if treasury_type_changed? && treasury_type_was == "supplier_ap"
  end
end