# frozen_string_literal: true

module Accounting
  # Assembles a live Chart of Accounts from existing treasury, income, and
  # expense data. Read-only — no new tables required. Relies on Tenantable
  # default scopes being active (Current.company must be set by the caller).
  class ChartOfAccountsService
    attr_reader :start_date, :end_date

    # location: narrows the revenue and expense figures to one branch — a
    # location id, or JournalEntry::COMPANY_WIDE for entries with no branch.
    # nil reads every entry. Balance-sheet figures ignore it: a branch has no
    # balance sheet of its own here.
    def initialize(start_date: nil, end_date: nil, location: nil)
      @start_date = start_date
      @end_date   = end_date
      @location   = location.presence
    end

    attr_reader :location

    AccountLine = Struct.new(
      :code, :name, :account_type, :subtype, :balance_cents, :normal_balance,
      keyword_init: true
    )

    CURRENT_ASSET_TYPES = %w[cash_drawer bank safe petty_cash mobile_wallet other].freeze

    ASSET_BASE_CODES = {
      "cash_drawer"   => 1000,
      "bank"          => 1100,
      "safe"          => 1200,
      "petty_cash"    => 1300,
      "mobile_wallet" => 1400,
      "other"         => 1500
    }.freeze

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

    # ── Current assets ────────────────────────────────────────────────

    def current_asset_lines
      @current_asset_lines ||= begin
        counters = Hash.new(0)
        treasury_lines = non_ap_treasuries.select { |t| CURRENT_ASSET_TYPES.include?(t.treasury_type) }.map do |t|
          base = ASSET_BASE_CODES.fetch(t.treasury_type, 1500)
          counters[base] += 1
          AccountLine.new(
            code:           base + counters[base],
            name:           t.name,
            account_type:   :asset,
            subtype:        t.treasury_type,
            balance_cents:  t.balance_cents,
            normal_balance: :debit
          )
        end
        treasury_lines + [sales_clearing_line, other_receivables_line].compact
      end
    end

    # Income booked but not yet collected — what a receipt voucher will clear.
    # Like sales clearing it has no treasury and lives only in the ledger, and
    # like it is read cumulatively: income recognised last year and still
    # uncollected is still owed to us today.
    def other_receivables_line
      return @other_receivables_line if defined?(@other_receivables_line)

      scope = JournalEntryLine.joins(:journal_entry)
        .where(journal_entries: { company_id: Current.company.id },
               account_code: JournalEntryService::OTHER_RECEIVABLES_CODE)
      scope = scope.where(journal_entries: { date: ..@end_date }) if @end_date
      balance = scope.sum(:debit_cents).to_i - scope.sum(:credit_cents).to_i

      @other_receivables_line =
        if balance.zero?
          nil
        else
          AccountLine.new(
            code:           JournalEntryService::OTHER_RECEIVABLES_CODE,
            name:           I18n.t("accounting.journal_entries.accounts.other_receivables",
                                   default: "Other receivables"),
            account_type:   :asset,
            subtype:        "other_receivable",
            balance_cents:  balance,
            normal_balance: :debit
          )
        end
    end

    # Sales recognised but not yet banked: a day's takings are recognised against
    # this account at day close, and each treasury clears its share as the money
    # lands — cash counted into the drawer, a wallet settled, a card payout
    # received. What is left is takings still in transit plus cash over/short.
    #
    # Unlike every other current asset this one has no treasury behind it — it
    # lives only in the ledger — so its balance is read straight from the journal
    # (debits less credits on 1160).
    #
    # Read cumulatively, never floored by @start_date. Money recognised in
    # December and still not banked is still owed to us in January, and the
    # balance sheet asks "what do we hold", not "what moved this year". It used
    # to take the period, which quietly dropped anything carried across a year
    # boundary while the treasury balances beside it — and 1170 and 2300 below —
    # were all as-of figures.
    def sales_clearing_line
      return @sales_clearing_line if defined?(@sales_clearing_line)

      scope = JournalEntryLine.joins(:journal_entry)
        .where(journal_entries: { company_id: Current.company.id },
               account_code: JournalEntryService::SALES_CLEARING_CODE)
      scope = scope.where(journal_entries: { date: ..@end_date }) if @end_date
      balance = scope.sum(:debit_cents).to_i - scope.sum(:credit_cents).to_i

      @sales_clearing_line =
        if balance.zero?
          nil
        else
          AccountLine.new(
            code:           JournalEntryService::SALES_CLEARING_CODE,
            name:           I18n.t("accounting.journal_entries.accounts.sales_clearing", default: "Sales clearing"),
            account_type:   :asset,
            subtype:        "sales_clearing",
            balance_cents:  balance,
            normal_balance: :debit
          )
        end
    end

    def total_current_assets_cents
      @total_current_assets_cents ||= current_asset_lines.sum(&:balance_cents)
    end

    # ── Non-current assets (fixed assets) ────────────────────────────

    def non_current_asset_lines
      @non_current_asset_lines ||= begin
        counters = Hash.new(0)
        FixedAsset.active.ordered.map do |fa|
          base = FIXED_ASSET_BASE_CODES.fetch(fa.asset_type, 1980)
          counters[base] += 1
          AccountLine.new(
            code:           base + counters[base],
            name:           fa.name,
            account_type:   :asset,
            subtype:        fa.asset_type,
            balance_cents:  fa.current_value_cents,
            normal_balance: :debit
          )
        end
      end
    end

    def total_non_current_assets_cents
      @total_non_current_assets_cents ||= non_current_asset_lines.sum(&:balance_cents)
    end

    def asset_lines
      @asset_lines ||= current_asset_lines + non_current_asset_lines
    end

    def total_assets_cents
      @total_assets_cents ||= total_current_assets_cents + total_non_current_assets_cents
    end

    # ── Accounts Payable (supplier AP, 2001+) ─────────────────────────

    def ap_liability_lines
      @ap_liability_lines ||= ap_treasuries.map do |t|
        AccountLine.new(
          code:           t.account_code,
          name:           t.name,
          account_type:   :liability,
          subtype:        "accounts_payable",
          balance_cents:  t.balance_cents,
          normal_balance: :credit
        )
      end
    end

    # ── Loans (2100+) ─────────────────────────────────────────────────

    def loan_liability_lines
      @loan_liability_lines ||= Loan.ordered.map do |loan|
        AccountLine.new(
          code:           loan.account_code,
          name:           loan.name,
          account_type:   :liability,
          subtype:        loan.loan_type,
          balance_cents:  loan.outstanding_balance_cents,
          normal_balance: :credit
        )
      end
    end

    # ── Other liabilities (ledger-only: tax payable, equipment payable) ──

    # Liabilities that exist only in the journal. Supplier AP has a treasury
    # behind it and a loan has a model of its own, so both are read from there;
    # these have neither, and were posted to all along while nothing read them
    # back. Tax payable (2100) and equipment payable (2200) have been
    # accumulating in the ledger and appearing on no statement, which means the
    # balance sheet has been understating what the company owes.
    #
    # Read cumulatively rather than over the selected period: money owed last
    # year is still owed today. That matches the treasury and loan balances
    # beside it, which are as-of figures too.
    def other_liability_lines
      @other_liability_lines ||= begin
        names = ledger_liability_lines.pluck(:account_code, :account_name).to_h

        ledger_liability_lines
          .group(:account_code)
          .pluck(Arel.sql("account_code"), Arel.sql("SUM(credit_cents) - SUM(debit_cents)"))
          .reject { |code, _| covered_liability_codes.include?(code) }
          .filter_map { |code, cents|
            balance = cents.to_i
            next if balance.zero?

            AccountLine.new(
              code:           code,
              name:           JournalEntryService.account_display_name(code, names[code]),
              account_type:   :liability,
              subtype:        "other_payable",
              balance_cents:  balance,
              normal_balance: :credit
            )
          }.sort_by(&:code)
      end
    end

    # ── Staff current accounts (2500+) ────────────────────────────────

    # Every employee's own account as one line: what the company owes its
    # staff for months finalized and not yet paid out, less whatever was paid
    # ahead of earnings. Negative means staff owe the company on balance.
    # Cumulative, like every other balance here.
    def staff_balance_line
      return @staff_balance_line if defined?(@staff_balance_line)

      scope = JournalEntryLine.joins(:journal_entry)
        .where(journal_entries: { company_id: Current.company.id }, account_code: staff_account_codes)
      scope = scope.where(journal_entries: { date: ..@end_date }) if @end_date
      balance = scope.sum(:credit_cents).to_i - scope.sum(:debit_cents).to_i

      @staff_balance_line =
        if balance.zero?
          nil
        else
          AccountLine.new(
            code:           User::WAGES_ACCOUNT_CODE_BASE,
            name:           I18n.t("accounting.journal_entries.accounts.staff_accounts"),
            account_type:   :liability,
            subtype:        "staff_accounts",
            balance_cents:  balance,
            normal_balance: :credit
          )
        end
    end

    def liability_lines
      @liability_lines ||= ap_liability_lines + loan_liability_lines + [staff_balance_line].compact + other_liability_lines
    end

    def total_liabilities_cents
      @total_liabilities_cents ||= liability_lines.sum(&:balance_cents)
    end

    # ── Equity ────────────────────────────────────────────────────────

    def partner_equity_lines
      @partner_equity_lines ||= Partner.ordered.map do |partner|
        AccountLine.new(
          code:           partner.account_code,
          name:           partner.name,
          account_type:   :equity,
          subtype:        "partner_account",
          balance_cents:  partner.balance_cents,
          normal_balance: :credit
        )
      end
    end

    def total_partner_equity_cents
      @total_partner_equity_cents ||= partner_equity_lines.sum(&:balance_cents)
    end

    # Retained Earnings = total equity residual after partner current accounts
    def retained_earnings_cents
      @retained_earnings_cents ||= total_equity_cents - total_partner_equity_cents
    end

    def equity_lines
      @equity_lines ||= begin
        retained = AccountLine.new(
          code:           3001,
          name:           I18n.t("accounting.chart_of_accounts.retained_earnings"),
          account_type:   :equity,
          subtype:        "retained_earnings",
          balance_cents:  retained_earnings_cents,
          normal_balance: :credit
        )
        [retained] + partner_equity_lines
      end
    end

    # Assets - Liabilities (now includes loans, so balance sheet holds)
    def total_equity_cents
      @total_equity_cents ||= total_assets_cents - total_liabilities_cents
    end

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

    def non_ap_treasuries
      @non_ap_treasuries ||= Treasury
        .active
        .where.not(treasury_type: "supplier_ap")
        .order(:position, :name)
    end

    def ap_treasuries
      @ap_treasuries ||= Treasury
        .active
        .where(treasury_type: "supplier_ap")
        .order(:name)
    end

    def staff_account_codes
      @staff_account_codes ||= User.unscoped.where(company_id: Current.company.id).pluck(:wages_account_code)
    end

    # Liability postings, cumulative up to the end of the period. Deliberately
    # not floored by @start_date: a balance owed is a running total, not a
    # period movement.
    def ledger_liability_lines
      @ledger_liability_lines ||= begin
        scope = JournalEntryLine.joins(:journal_entry)
          .where(journal_entries: { company_id: Current.company.id })
          .where(account_type: "liability")
        scope = scope.where(journal_entries: { date: ..@end_date }) if @end_date
        scope
      end
    end

    # Codes already reported from a source of their own, so the ledger copy of
    # the same posting is not counted a second time.
    #
    # Supplier AP is counted across every AP treasury, active or not, because
    # `ap_liability_lines` shows only the active ones — taking the narrower
    # list here would let a deactivated supplier's code leak into "other" and
    # be double-counted.
    def covered_liability_codes
      @covered_liability_codes ||= begin
        ap_codes = Treasury.unscoped
          .where(company_id: Current.company.id, treasury_type: "supplier_ap")
          .pluck(:account_code)

        (ap_codes + Loan.ordered.pluck(:account_code) + staff_account_codes).to_set
      end
    end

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
