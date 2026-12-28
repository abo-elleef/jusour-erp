# frozen_string_literal: true

class Customer < ApplicationRecord
  include Tenantable
  include MoneyInputs
  include Accountable
  include ContactPhones

  INDEX_SORTABLE_COLUMNS = %w[name phone loyalty_points total_spent_cents created_at next_follow_up_at].freeze
  INDEX_DEFAULT_SORT = "created_at"
  INDEX_DEFAULT_SORT_DIRECTION = "desc"

  # regular = the everyday customer (a "doctor" in dental terms; cash/immediate);
  # commercial = a credit client with negotiated pricing and an AR balance.
  CUSTOMER_TYPES = %w[regular commercial].freeze

  # A duplicate merged into another customer (Customers::Merge) is kept but out
  # of sight everywhere: lists, pickers, searches, follow-ups. Its old links
  # open the customer it was merged into. Reach it with Customer.including_merged.
  default_scope { where(merged_into_id: nil) }
  belongs_to :merged_into, class_name: "Customer", optional: true
  belongs_to :merged_by, class_name: "User", optional: true

  has_many :orders, dependent: :nullify
  has_many :loyalty_transactions, dependent: :destroy
  # SPIKE (AR): the customer's Accounts-Receivable ledger treasury. Its balance is
  # the amount this customer currently owes us. Created lazily on first credit sale
  # (mirrors Supplier#ap_treasury), so ordinary POS customers never get one.
  belongs_to :ar_treasury, class_name: "Treasury", foreign_key: :treasury_id, optional: true
  belongs_to :price_tier, optional: true
  # Who deleted this customer (soft delete, see #soft_delete).
  belongs_to :deleted_by, class_name: "User", optional: true
  # The lead this customer was converted from, if any — see Lead#convert!.
  belongs_to :originating_lead, class_name: "Lead", optional: true
  # Who blocked this customer from self-ordering on the public menu, if anyone.
  belongs_to :blocked_by, class_name: "User", optional: true
  # The salesperson who owns this customer. Reps without sales:see_all only see
  # their own customers (Sales::OwnershipScope); unassigned ones wait for a
  # manager to assign them.
  belongs_to :assigned_user, class_name: "User", optional: true
  has_many :customer_invoices, dependent: :restrict_with_error
  # The customer's own timeline after it exists (Bazzar slice F); the lead's
  # history before conversion stays on originating_lead.lead_activities.
  has_many :customer_activities, dependent: :destroy
  has_many :tickets, dependent: :restrict_with_error
  has_many :addresses, class_name: "CustomerAddress", dependent: :destroy, inverse_of: :customer
  # Self-order requests keep their own name/phone snapshot, so they survive the
  # customer; without this the FK on online_order_requests raised a 500 on delete.
  has_many :online_order_requests, dependent: :nullify
  has_many :storefront_order_requests, dependent: :nullify
  # Browsers where the customer proved their phone on the public menu.
  has_many :customer_devices, dependent: :delete_all
  # A lead converted into this customer goes back to pointing at nobody.
  has_many :converted_leads, class_name: "Lead", dependent: :nullify
  # Money documents: a customer with credit notes or an AR ledger stays.
  has_many :credit_notes, dependent: :restrict_with_error
  has_many :treasuries, dependent: :restrict_with_error

  accepts_nested_attributes_for :addresses, allow_destroy: true,
    reject_if: proc { |attrs| attrs["address"].to_s.strip.blank? }

  before_validation :normalize_contact_fields

  validates :customer_type, inclusion: { in: CUSTOMER_TYPES }
  validates :discount_override_percent,
    numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 100 }, allow_nil: true
  validates :credit_warning_limit_cents, :credit_hard_limit_cents,
    numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validates :credit_terms_days, numericality: { only_integer: true, greater_than_or_equal_to: 0 }, allow_nil: true
  validates :email, uniqueness: { scope: :company_id }, allow_blank: true
  validate :email_or_phone_present
  validate :phones_must_differ
  validate :phones_not_used_by_another_customer
  validate :assigned_user_in_company

  monetize :total_spent_cents, allow_nil: false
  money_input :credit_warning_limit_cents, :credit_hard_limit_cents

  def self.ransackable_attributes(_auth_object = nil)
    %w[name email phone phone_secondary legacy_code loyalty_points total_spent_cents created_at updated_at
       assigned_user_id]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[addresses]
  end

  # Orders a customer counts on the customers list: completed POS orders plus
  # realized (confirmed/historical) customer invoices — the same sources that
  # feed total_spent_cents (Loyalty::AwardPointsService, invoice/credit-note
  # confirmation). Spend = orders net of tips + invoices − realized credit notes.
  # from/to (dates, either may be nil) narrow it to orders on those days: the
  # order's business_date, the invoice_date, the credit_note_date.
  def self.order_count_sql(from: nil, to: nil)
    "((#{stats_subquery("orders", "COUNT(*)", "status = 'completed'", "business_date", from, to)}) + " \
      "(#{stats_subquery("customer_invoices", "COUNT(*)", "status IN ('confirmed', 'historical')",
                         "invoice_date", from, to)}))"
  end

  def self.order_spend_sql(from: nil, to: nil)
    "(#{stats_subquery("orders", "COALESCE(SUM(total_cents - tip_cents), 0)", "status = 'completed'",
                       "business_date", from, to)}) + " \
      "(#{stats_subquery("customer_invoices", "COALESCE(SUM(total_cents), 0)",
                         "status IN ('confirmed', 'historical')", "invoice_date", from, to)}) - " \
      "(#{stats_subquery("credit_notes", "COALESCE(SUM(total_cents), 0)",
                         "status IN ('confirmed', 'historical')", "credit_note_date", from, to)})"
  end

  # Newest invoice_date among the customer's realized invoices (confirmed or
  # historical — never draft, awaiting confirmation or void), or NULL. One
  # backward probe of index_customer_invoices_realized_on_customer_and_date.
  def self.last_invoice_date_sql
    stats_subquery("customer_invoices", "MAX(invoice_date)", "status IN ('confirmed', 'historical')",
                   "invoice_date", nil, nil)
  end

  # #ar_balance_cents as SQL: + they owe us, − we owe them.
  def self.ar_balance_sql
    "COALESCE((SELECT t.balance_cents FROM treasuries t WHERE t.id = customers.treasury_id), 0)"
  end

  def self.stats_subquery(table, aggregate, condition, date_column, from, to)
    sql = "SELECT #{aggregate} FROM #{table} s WHERE s.customer_id = customers.id AND s.#{condition}"
    sql += " AND s.#{date_column} >= #{connection.quote(from.to_date)}" if from
    sql += " AND s.#{date_column} <= #{connection.quote(to.to_date)}" if to
    sql
  end
  private_class_method :stats_subquery

  # Soft delete. Not a default scope on purpose: invoices, orders and reports
  # reach the customer through joins, and past sales must keep their customer.
  # So every list to work from and every picker asks for `kept`; a lookup by
  # phone asks for everyone, because a deleted customer still owns their number
  # (and comes back when they buy — RestoresCustomer).
  scope :kept, -> { where(deleted_at: nil) }
  scope :deleted, -> { where.not(deleted_at: nil) }

  # By what the AR ledger says (#ar_balance_cents). No ledger is a zero balance,
  # so such a customer is in neither list.
  scope :owing_us, -> { where(treasury_id: Treasury.where("treasuries.balance_cents > 0").select(:id)) }
  scope :in_credit, -> { where(treasury_id: Treasury.where("treasuries.balance_cents < 0").select(:id)) }

  scope :blocked, -> { where.not(blocked_at: nil) }

  # Follow-ups (Bazzar): the assigned rep's next planned contact. Due means
  # today or already past — the same rule as the "due" filter on the customer
  # list and the morning reminder (Customers::FollowUpNotifier).
  scope :due_for_follow_up, -> { kept.where(next_follow_up_at: ..Date.current) }

  # Friday is the team's day off: an automatic follow-up never lands on it.
  FOLLOW_UP_DAYS_OFF = [5].freeze

  def self.follow_up_working_day?(date)
    FOLLOW_UP_DAYS_OFF.exclude?(date.wday)
  end

  # The first working day on or after +date+.
  def self.follow_up_working_day(date)
    date = date.to_date
    date += 1 until follow_up_working_day?(date)
    date
  end

  # Where a contact (or a sale) on +contact_on+ moves the next follow-up, by the
  # company cadence (Setting.customer_follow_up_every_days). nil when it is off.
  def self.next_follow_up_date_after(contact_on)
    days = Setting.customer_follow_up_every_days
    follow_up_working_day(contact_on.to_date + days) if days.positive?
  end

  # Every customer of the company, merged duplicates included.
  def self.including_merged
    unscope(where: :merged_into_id)
  end

  # Only the merged duplicates (the Merged tab).
  def self.merged_duplicates
    including_merged.where.not(merged_into_id: nil)
  end

  # The live customer for an old-system code: a merged duplicate's code leads
  # to the customer it was merged into, so legacy imports never re-create it.
  def self.find_by_legacy_code(code)
    return nil if code.blank?

    find_by(legacy_code: code) || including_merged.find_by(legacy_code: code)&.merge_survivor
  end

  def merged? = merged_into_id.present?

  # The customer that finally holds this one's records (follows chained merges).
  def merge_survivor
    customer = self
    seen = []
    while customer.merged_into_id && seen.exclude?(customer.id)
      seen << customer.id
      customer = Customer.including_merged.find(customer.merged_into_id)
    end
    customer
  end

  def follow_up_overdue?   = next_follow_up_at.present? && next_follow_up_at < Date.current
  def follow_up_due_today? = next_follow_up_at == Date.current

  # A blocked customer cannot place online (self-)orders. Staff can still sell to
  # them at the register: the block is about the public menu, not the person.
  def blocked?
    blocked_at.present?
  end

  def block!(by:, reason:)
    update!(blocked_at: Time.current, blocked_by: by, blocked_reason: reason.to_s.strip.presence)
  end

  def unblock!
    update!(blocked_at: nil, blocked_by: nil, blocked_reason: nil)
  end

  def deleted? = deleted_at.present?

  # Proved the phone with a WhatsApp code on the public menu (CustomerSignIn).
  def phone_verified? = phone_verified_at.present?

  # Takes the customer out of the lists and pickers, keeping every record.
  # False, with the reasons in errors, while something is still open with them.
  # update_columns: an old row failing a newer validation must still delete.
  def soft_delete(by:)
    with_lock do
      errors.clear
      next true if deleted?

      errors.add(:base, I18n.t("customers.deletion.blocked.balance")) unless ar_balance_cents.zero?
      if customer_invoices.where(status: %w[draft pending_payment_confirmation]).exists?
        errors.add(:base, I18n.t("customers.deletion.blocked.open_invoices"))
      end
      errors.add(:base, I18n.t("customers.deletion.blocked.open_orders")) if orders.open_orders.exists?
      next false if errors.any?

      update_columns(deleted_at: Time.current, deleted_by_id: by&.id, updated_at: Time.current)
      customer_activities.create!(user: by, activity_type: "customer_deleted")
      true
    end
  end

  def restore!(by:)
    with_lock do
      next unless deleted?

      update_columns(deleted_at: nil, deleted_by_id: nil, updated_at: Time.current)
      customer_activities.create!(user: by, activity_type: "customer_restored")
    end
  end

  def display_name
    name.presence || phone.presence || phone_secondary.presence || email.presence || "Customer"
  end

  # Amount this customer currently owes us (0 when they have no AR ledger).
  def ar_balance_cents
    ar_treasury&.balance_cents || 0
  end

  # What we owe the customer: a negative AR balance (credit notes beyond what
  # they owed), less what invoices awaiting payment approval already hold. An
  # invoice may spend up to this; pass it as +except+ so its own hold is free.
  def available_credit_cents(except: nil)
    return 0 unless ar_balance_cents.negative?

    [-ar_balance_cents - held_credit_cents(except: except), 0].max
  end

  # Credit set aside for invoices awaiting payment approval, and the payments
  # already received for split invoices not confirmed yet.
  def held_credit_cents(except: nil)
    others = customer_invoices.where.not(id: except&.id)
    others.pending_payment_confirmation.sum(:customer_credit_cents) +
      CustomerInvoicePayment.received.where(customer_invoice_id: others.where(status: %w[draft pending_payment_confirmation]).select(:id))
                            .sum(:amount_cents)
  end

  # How much of the credit +invoice+ holds is still there to approve it with.
  # An on-account sale made since is a debt of its own, so what it still owes is
  # added back; credit paid out to the customer is really gone.
  def credit_left_for_held_invoice_cents(invoice)
    owed_since = customer_invoices.confirmed.where(payment_method: CustomerInvoice::ON_ACCOUNT)
                                  .where("customer_invoices.confirmed_at > ?", invoice.submitted_for_approval_at)
                                  .sum(Arel.sql("customer_invoices.total_cents - customer_invoices.amount_paid_cents")).to_i
    [owed_since - ar_balance_cents - held_credit_cents(except: invoice), 0].max
  end

  # Accountable — see Supplier#to_account: a customer's account is its AR
  # treasury's, not its own.
  def to_account
    ar_treasury&.to_account
  end

  def commercial?
    customer_type == "commercial"
  end

  # The discount % applied to this customer's sale lines: a per-customer override
  # wins over their tier; neither set means no discount.
  def effective_discount_percent
    return discount_override_percent if discount_override_percent.present?

    price_tier&.discount_percent || 0
  end

  # Credit standing for a prospective AR balance (e.g. after adding a new invoice):
  #   :blocked  — at/over the hard limit (sale must be refused)
  #   :warning  — at/over the soft warning limit (allowed, but flag it)
  #   :ok       — within limits (or no limits configured)
  def credit_status_for(prospective_balance_cents)
    if credit_hard_limit_cents.present? && prospective_balance_cents > credit_hard_limit_cents
      :blocked
    elsif credit_warning_limit_cents.present? && prospective_balance_cents > credit_warning_limit_cents
      :warning
    else
      :ok
    end
  end

  def default_address
    addresses.find_by(is_default: true) || addresses.ordered.first
  end

  # Catch DB unique-index races (and any validation misses) as model errors
  # instead of bubbling ActiveRecord::RecordNotUnique as a 500.
  def save(**options, &block)
    super
  rescue ActiveRecord::RecordNotUnique => error
    recover_from_unique_violation(error)
    false
  end

  def save!(**options, &block)
    save(**options, &block) || raise(ActiveRecord::RecordInvalid, self)
  end

  private

  def normalize_contact_fields
    self.name = name.to_s.strip.presence
    self.email = email.to_s.strip.presence
    # Digits and separators are handled by ContactPhones (only when a phone changes).
    self.phone = phone.to_s.strip.presence
    self.phone_secondary = phone_secondary.to_s.strip.presence
  end

  def email_or_phone_present
    return if email.present? || phone.present?

    errors.add(:base, I18n.t("customers.errors.email_or_phone_required"))
  end

  def assigned_user_in_company
    return if assigned_user.blank? || assigned_user.company_id == company_id

    errors.add(:assigned_user_id, :invalid)
  end

  def phones_must_differ
    return if phone.blank? || phone_secondary.blank?
    return unless phone == phone_secondary

    errors.add(:phone_secondary, I18n.t("customers.errors.phones_must_differ"))
  end

  # Neither phone may be another customer's phone or secondary phone (the
  # unique indexes back this up per column). The error names that customer and
  # its rep, and carries it as `conflict:` so the form can link to it.
  def phones_not_used_by_another_customer
    return if company_id.blank?

    scope = self.class.unscoped_by_company.where(company_id: company_id)
    scope = scope.where.not(id: id) if persisted?

    ContactPhones::PHONE_COLUMNS.each do |column|
      number = self[column]
      next if number.blank?

      holder = scope.where("customers.phone = :number OR customers.phone_secondary = :number", number: number)
                    .order(:id).first
      next unless holder

      errors.add(column, ContactPhones.in_use_message(holder, number), conflict: holder, phone: number)
    end
  end

  def recover_from_unique_violation(error)
    message = error.message.to_s
    if message.match?(/phone_secondary/i)
      errors.add(:phone_secondary, I18n.t("customers.errors.phone_taken"))
    elsif message.match?(/phone/i)
      errors.add(:phone, I18n.t("customers.errors.phone_taken"))
    elsif message.match?(/email/i)
      errors.add(:email, I18n.t("customers.errors.email_taken"))
    else
      errors.add(:base, I18n.t("customers.errors.contact_taken"))
    end
  end
end
