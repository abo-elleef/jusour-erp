# frozen_string_literal: true

module Accounting
  # One-off: brings SAQR's journal in line with its treasuries, with the eight
  # entries the accountants approved on 2026-12-27.
  #
  # Written to the journal only. The manual entry page also moves the treasuries
  # named on its lines, and here the treasuries are right and the journal is not.
  #
  # The amounts are the approved ones, not worked out at posting time. Every
  # account's difference is checked against them first, so if anything has moved
  # since approval nothing is posted. Running it twice is refused the same way.
  class SaqrLedgerAlignment
    COMPANY_SLUG = "saqr"
    AUDIT_ACTION = "journal_entry.ledger_alignment"
    # The last movement recorded in a treasury without a journal entry.
    OPENING_DATE = Date.new(2026, 7, 15)

    Entry = Struct.new(:description, :treasuries, :others, :date, keyword_init: true)

    # Cents, debit positive. `treasuries` by account code, `others` by system account.
    ENTRIES = [
      Entry.new(
        description: "أرصدة افتتاحية — حركات قبل بداية القيود", date: OPENING_DATE,
        treasuries: { 1202 => 60_967_300, 1201 => 10_557_800, 1501 => 437_500, 2020 => -17_879_524,
                      2012 => -7_079_126, 2007 => -2_394_500, 2019 => -2_821_209, 2026 => -2_097_000,
                      2048 => -1_000_000, 2015 => -462_000 },
        others: { CAPITAL: -38_229_241 }
      ),
      Entry.new(
        description: "تصحيح — إثبات السداد المباشر على حسابات الموردين",
        treasuries: { 2020 => 59_200_000, 2012 => 15_500_000, 2007 => 5_394_500, 2019 => 5_880_500,
                      2023 => 3_000_000, 2039 => 2_125_000, 2026 => 3_542_500, 2015 => 1_462_000,
                      2016 => 935_000, 2003 => 36_500 },
        others: { EQUITY: -97_076_000 }
      ),
      # Twice each amount: half undoes the entry posted the wrong way round (to
      # retained earnings), half posts it the right way (against purchases).
      Entry.new(
        description: "تصحيح — خصومات ومرتجعات الموردين المسجلة بعكس الاتجاه",
        treasuries: { 2020 => 990_000, 2012 => 980_000, 2007 => 475_000, 2019 => 158_200,
                      2048 => 2_000_000, 2003 => -73_000 },
        others: { EQUITY: -2_265_100, PURCHASES: -2_265_100 }
      ),
      Entry.new(
        description: "تصحيح — قيد سداد معكوس JE-2026-00394",
        treasuries: { 2029 => 3_170_000, 1201 => -3_170_000 }, others: {}
      ),
      Entry.new(
        description: "تصحيح — راتب يوليو مكرر JE-2026-00127",
        treasuries: { 1201 => 1_300_000 }, others: { SALARIES: -1_300_000 }
      ),
      Entry.new(
        description: "تصحيح — سداد مصروف مواصلات 2026-09-19",
        treasuries: { 1201 => -15_000 }, others: { ACCRUED_EXPENSES: 15_000 }
      ),
      Entry.new(
        description: "تصحيح — قيمة الفاتورة VI-2026-00066",
        treasuries: { 2029 => 5_000 }, others: { PURCHASES: -5_000 }
      ),
      Entry.new(
        description: "تصحيح — درج تجريبي 2026-07-30",
        treasuries: { 1033 => -20_000 }, others: { EQUITY: 20_000 }
      )
    ].freeze

    # What the entries together do to each treasury account.
    CORRECTIONS = ENTRIES.each_with_object(Hash.new(0)) { |entry, sums|
      entry.treasuries.each { |code, cents| sums[code] += cents }
    }.freeze

    Check = Struct.new(:treasury, :difference_cents, :approved_cents, keyword_init: true) do
      def ok? = difference_cents == approved_cents
    end

    Refused = Class.new(StandardError)

    # Expects Current.company to be SAQR.
    def initialize(user:)
      @user = user
    end

    # Journal minus treasury movements, debit positive, beside what was approved.
    def checks
      CORRECTIONS.map do |code, cents|
        treasury = treasuries.fetch(code)
        Check.new(treasury: treasury, difference_cents: difference(treasury), approved_cents: -cents)
      end
    end

    def post!
      ActiveRecord::Base.transaction do
        Treasury.where(id: treasuries.values.map(&:id)).order(:id).lock.load
        raise Refused, "the differences are not the approved ones" unless checks.all?(&:ok?)

        before = treasury_state
        posted = ENTRIES.map { |entry| post_entry!(entry) }
        raise Refused, "a difference is left after posting" unless checks.all? { |c| c.difference_cents.zero? }
        raise Refused, "a treasury balance moved" unless treasury_state == before

        posted
      end
    end

    private

    def treasuries
      @treasuries ||= CORRECTIONS.keys.index_with { |code| Treasury.where(account_code: code).sole }
    end

    def difference(treasury)
      journal = JournalEntryLine.joins(:journal_entry)
        .where(treasury_id: treasury.id, journal_entries: { company_id: Current.company.id })
        .sum("debit_cents - credit_cents").to_i
      held = TreasuryTransaction.where(treasury_id: treasury.id).sum(:amount_cents)
      journal - (treasury.treasury_type == "supplier_ap" ? -held : held)
    end

    def treasury_state
      ids = treasuries.values.map(&:id)
      [Treasury.where(id: ids).order(:id).pluck(:id, :balance_cents),
       TreasuryTransaction.where(treasury_id: ids).group(:treasury_id).order(:treasury_id).pluck(:treasury_id, Arel.sql("COUNT(*)"), Arel.sql("SUM(amount_cents)"))]
    end

    def post_entry!(entry)
      lines = entry.treasuries.map { |code, cents| line(treasuries.fetch(code), cents) } +
              entry.others.map { |name, cents| line(SystemAccount.const_get(name), cents) }
      record = JournalEntry.create!(
        company: Current.company, created_by: @user, entry_type: "auto",
        entry_number: JournalEntry.next_entry_number(Current.company.id),
        date: entry.date || Date.current, description: entry.description, lines_attributes: lines
      )
      AuditLogEntry.record!(
        action: AUDIT_ACTION, record: record, user: @user,
        changes_snapshot: { entry_number: record.entry_number, date: record.date.to_s, description: record.description,
                            lines: lines.map { |l| l.slice(:account_code, :account_name, :debit_cents, :credit_cents) } }
      )
      record
    end

    def line(account, cents)
      ref = account.to_account
      { account_code: ref.code, account_name: ref.name, account_type: ref.account_type, treasury_id: ref.treasury_id,
        debit_cents: [cents, 0].max, credit_cents: [-cents, 0].max }
    end
  end
end
