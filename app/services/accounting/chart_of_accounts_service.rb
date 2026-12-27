# frozen_string_literal: true

module Accounting
  # Revenue and expenses over a period, read from the journal: the P&L's
  # figures. What the company holds and owes is BalanceSheetService's. Relies on
  # Current.company being set by the caller.
  class ChartOfAccountsService
    attr_reader :start_date, :end_date

    # location: narrows the revenue and expense figures to one branch — a
    # location id, or JournalEntry::COMPANY_WIDE for entries with no branch.
    # nil reads every entry.
    def initialize(start_date: nil, end_date: nil, location: nil)
      @start_date = start_date
      @end_date   = end_date
      @location   = location.presence
    end

    attr_reader :location

    AccountLine = Struct.new(
      :code, :name, :account_type, :subtype, :balance_cents, :normal_balance,
      keyword_init: true
    ) do
      # The account's key in TrialBalanceService and the general ledger.
      def ledger_key = "c:#{code}"
    end

    FIXED_ASSET_BASE_CODES = {
      "equipment"             => 1600,
      "furniture"             => 1700,
      "vehicle"               => 1800,
      "property"              => 1900,
      "leasehold_improvement" => 1950,
      "other"                 => 1980
    }.freeze

    FIXED_EXPENSE_ACCOUNTS = [
      { code: JournalEntryService::COGS_CODE,      name_key: "accounting.journal_entries.accounts.purchases" },
      { code: JournalEntryService::INTEREST_CODE,  name_key: "accounting.loans.interest_expense_account" }
    ].freeze

    # The payroll expense accounts. Only Salaries (5501) is posted to now —
    # finalizing a month debits it with what was earned. Advances (5500) and
    # Staff meals (5502) hold history from before each employee had their own
    # account, plus anything posted there by hand, so they still count towards
    # the one "Wages and salaries" line — see wages_expense_line.
    POOLED_WAGES_CODES = [
      JournalEntryService::ADVANCE_CODE,
      JournalEntryService::SALARY_CODE,
      JournalEntryService::STAFF_MEAL_CODE
    ].freeze
    WAGES_SUMMARY_CODE = JournalEntryService::SALARY_CODE

    # ── Revenue ───────────────────────────────────────────────────────

    # Read from the ledger, not from the Income table, so every way the company
    # earns money lands in one place: manual income, POS takings recognised at
    # day close, and credit sales invoiced to customers. (Income rows post their
    # own entries, so nothing is lost by no longer reading that table directly —
    # and reading both would double-count.)
    def revenue_lines
      @revenue_lines ||= ledger_totals(:revenue).map do |code, (name, cents)|
        AccountLine.new(
          code:           code,
          name:           name,
          account_type:   :revenue,
          subtype:        "income",
          balance_cents:  cents,
          normal_balance: :credit
        )
      end
    end

    def total_revenue_cents
      @total_revenue_cents ||= revenue_lines.sum(&:balance_cents)
    end

    # ── Expenses — dynamic categories ────────────────────────────────

    # Everything the ledger charges to an expense account except the fixed system
    # accounts, which `fixed_expense_lines` already reads from the same place.
    # Picks up goods bought on a vendor invoice (5100), which the Expense table
    # never saw, and drops the auto-generated COGS rows, which are a management
    # figure rather than a ledger fact — the app expenses stock when it is bought,
    # so charging it again when it is sold would count the same cost twice.
    def dynamic_expense_lines
      @dynamic_expense_lines ||= ledger_totals(:expense)
        .except(*FIXED_EXPENSE_ACCOUNTS.map { |a| a[:code] }, *POOLED_WAGES_CODES)
        .map do |code, (name, cents)|
        AccountLine.new(
          code:           code,
          name:           name,
          account_type:   :expense,
          subtype:        "expense",
          balance_cents:  cents,
          normal_balance: :debit
        )
      end
    end

    # ── Expenses — fixed system accounts (payroll, COGS, interest) ───

    def fixed_expense_lines
      @fixed_expense_lines ||= begin
        je_scope = JournalEntryLine.joins(:journal_entry)
                                   .where(journal_entries: { company_id: Current.company.id })
        if @start_date && @end_date
          je_scope = je_scope.where(journal_entries: { date: @start_date..@end_date })
        end
        je_scope = for_branch(je_scope)
        lines = FIXED_EXPENSE_ACCOUNTS.filter_map do |acct|
          total = je_scope.where(account_code: acct[:code]).sum(:debit_cents)
          next if total == 0

          AccountLine.new(
            code:           acct[:code],
            name:           I18n.t(acct[:name_key]),
            account_type:   :expense,
            subtype:        "fixed_expense",
            balance_cents:  total,
            normal_balance: :debit
          )
        end
        wages_line = wages_expense_line(je_scope)
        lines << wages_line if wages_line
        lines
      end
    end

    # Every payroll expense code as one "Wages and salaries" figure. Netted
    # (debits less credits) so a month undone and re-finalized can't count
    # twice.
    def wages_expense_line(je_scope)
      scope = je_scope.where(account_code: POOLED_WAGES_CODES)
      total = scope.sum(:debit_cents) - scope.sum(:credit_cents)
      return nil if total.zero?

      AccountLine.new(
        code:           WAGES_SUMMARY_CODE,
        name:           I18n.t("accounting.journal_entries.accounts.wages_and_salaries"),
        account_type:   :expense,
        subtype:        "fixed_expense",
        balance_cents:  total,
        normal_balance: :debit
      )
    end

    def expense_lines
      @expense_lines ||= dynamic_expense_lines + fixed_expense_lines
    end

    def total_expenses_cents
      @total_expenses_cents ||= expense_lines.sum(&:balance_cents)
    end

    def net_income_cents
      @net_income_cents ||= total_revenue_cents - total_expenses_cents
    end

    # ── Trading Account helpers ───────────────────────────────────────
    # Total of vendor purchases debited to account 5100 in the period.
    PURCHASES_CODE = 5100

    def purchases_cents
      @purchases_cents ||= begin
        scope = journal_lines.where(account_code: PURCHASES_CODE)
        scope.sum(:debit_cents).to_i - scope.sum(:credit_cents).to_i
      end
    end

    # Gross profit = Revenue − COGS (opening + purchases − closing).
    # opening_cents and closing_cents come from InventorySnapshot (user input).
    def gross_profit_cents(opening_cents:, closing_cents:)
      cogs = opening_cents.to_i + purchases_cents - closing_cents.to_i
      total_revenue_cents - cogs
    end

    PAYROLL_CODES = [WAGES_SUMMARY_CODE].freeze

    # Expenses excluding purchases (5100), for display below Gross Profit.
    def operating_expense_lines
      @operating_expense_lines ||= expense_lines.reject { |l| l.code == PURCHASES_CODE }
    end

    def payroll_expense_lines
      @payroll_expense_lines ||= operating_expense_lines.select { |l| PAYROLL_CODES.include?(l.code) }
    end

    def other_expense_lines
      @other_expense_lines ||= operating_expense_lines.reject { |l| PAYROLL_CODES.include?(l.code) }
    end

    def total_payroll_expense_cents
      @total_payroll_expense_cents ||= payroll_expense_lines.sum(&:balance_cents)
    end

    def total_other_expense_cents
      @total_other_expense_cents ||= other_expense_lines.sum(&:balance_cents)
    end

    def total_operating_expenses_cents
      @total_operating_expenses_cents ||= operating_expense_lines.sum(&:balance_cents)
    end

    private

    # { account_code => [name, balance_cents] } for one side of the ledger, ordered
    # by code. Revenue accounts are credit-normal and expense accounts debit-normal,
    # so each is netted in its own direction — a credit note debiting 4001 reduces
    # revenue, a refunded expense credited back reduces the expense.
    def ledger_totals(account_type)
      @ledger_totals ||= {}
      @ledger_totals[account_type] ||= begin
        scope = journal_lines.where(account_type: account_type.to_s)
        sign = account_type.to_sym == :revenue ? 1 : -1

        names = scope.pluck(:account_code, :account_name).to_h
        totals = scope.group(:account_code)
          .pluck(Arel.sql("account_code"),
                 Arel.sql("SUM(credit_cents) - SUM(debit_cents)"))

        totals.filter_map { |code, cents|
          balance = cents.to_i * sign
          next if balance.zero?

          [code, [names[code], balance]]
        }.sort_by(&:first).to_h
      end
    end

    def journal_lines
      scope = JournalEntryLine.joins(:journal_entry)
        .where(journal_entries: { company_id: Current.company.id })
      scope = scope.where(journal_entries: { date: @start_date..@end_date }) if @start_date && @end_date
      for_branch(scope)
    end

    def for_branch(scope)
      return scope unless @location

      location_id = @location == JournalEntry::COMPANY_WIDE ? nil : @location
      scope.where(journal_entries: { location_id: location_id })
    end
  end
end
