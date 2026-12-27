# frozen_string_literal: true

module Accounting
  # The balance sheet (الميزانية العمومية) on a date, read from the journal.
  # Built on the trial balance, so each figure is that account's closing balance
  # there and the two reports cannot disagree.
  #
  # Equity is read, not worked out as assets less liabilities: what is posted to
  # equity accounts, plus the profit the revenue and expense accounts add up to.
  # The two sides therefore agree only when the entries do (see balanced?).
  #
  # Stock is not here: purchases are expensed as they arrive and stock counts
  # post no entry, so the profit lines differ from the P&L by the stock change.
  class BalanceSheetService
    # ledger_key is nil when no single account in the general ledger adds up to
    # the line. subtype is the trial balance's section.
    Line = Struct.new(:code, :name, :subtype, :balance_cents, :ledger_key, :treasury, keyword_init: true)

    PROFIT_TYPES = %w[revenue expense].freeze

    attr_reader :as_of

    # include_zero: also list accounts with nothing on them, and those no entry
    # has reached yet — the chart of accounts names every account there is.
    def initialize(as_of:, include_zero: false)
      @as_of = as_of
      @include_zero = include_zero
    end

    # No year-end close is posted, so the year's own profit is split from what
    # earlier years earned by date.
    def year_start = as_of.beginning_of_year

    def current_asset_lines
      @current_asset_lines ||= account_lines(rows_of("asset").reject { |row| fixed_asset?(row) })
    end

    def non_current_asset_lines
      @non_current_asset_lines ||= account_lines(rows_of("asset").select { |row| fixed_asset?(row) })
    end

    # Employees' accounts read as one line, as on the chart of accounts.
    def liability_lines
      @liability_lines ||= begin
        staff, others = rows_of("liability").partition { |row| row.section == "staff" }
        (account_lines(others) + [staff_line(staff)].compact).sort_by { |line| line.code.to_i }
      end
    end

    def equity_lines
      @equity_lines ||= account_lines(rows_of("equity")) + [
        profit_line("prior_years_profit", prior_years_profit_cents),
        profit_line("current_year_profit", current_year_profit_cents)
      ].compact
    end

    def prior_years_profit_cents = -profit_rows.sum(&:opening_cents)
    def current_year_profit_cents = profit_rows.sum { |row| row.credit_cents - row.debit_cents }

    def total_current_assets_cents = current_asset_lines.sum(&:balance_cents)
    def total_non_current_assets_cents = non_current_asset_lines.sum(&:balance_cents)
    def total_assets_cents = total_current_assets_cents + total_non_current_assets_cents
    def total_liabilities_cents = liability_lines.sum(&:balance_cents)
    def total_equity_cents = equity_lines.sum(&:balance_cents)
    def total_liabilities_and_equity_cents = total_liabilities_cents + total_equity_cents

    def balanced? = total_assets_cents == total_liabilities_and_equity_cents

    private

    def rows
      @rows ||= begin
        trial_balance = TrialBalanceService.new(start_date: year_start, end_date: as_of)
        posted = trial_balance.call.rows
        @include_zero ? posted + unposted_rows(trial_balance, posted.map { |row| row.account.key }.to_set) : posted
      end
    end

    def unposted_rows(trial_balance, posted_keys)
      [*Treasury.active.ordered, *Loan.ordered, *Partner.ordered].filter_map do |record|
        treasury = record if record.is_a?(Treasury)
        ref = record.to_account
        key = treasury ? "t:#{treasury.id}" : "c:#{ref.code}"
        next if posted_keys.include?(key)

        account = TrialBalanceService::Account.new(key: key, code: ref.code, name: ref.name,
                                                   account_type: ref.account_type, treasury: treasury)
        TrialBalanceService::Row.new(account: account, section: trial_balance.section_for(account),
                                     opening_cents: 0, debit_cents: 0, credit_cents: 0)
      end
    end

    def rows_of(type) = rows.select { |row| row.account.account_type == type }
    def profit_rows = rows.select { |row| PROFIT_TYPES.include?(row.account.account_type) }
    def fixed_asset?(row) = row.section == "fixed_assets"

    # An account's balance in its own direction: what an asset holds, what a
    # liability owes.
    def balance_of(row) = row.account.credit_normal? ? -row.closing_cents : row.closing_cents

    def account_lines(rows)
      rows.filter_map do |row|
        balance = balance_of(row)
        next if balance.zero? && !@include_zero

        Line.new(code: row.account.code, name: name_of(row), subtype: row.section,
                 balance_cents: balance, ledger_key: row.account.key, treasury: row.account.treasury)
      end
    end

    def staff_line(rows)
      balance = rows.sum { |row| balance_of(row) }
      return if balance.zero?

      Line.new(code: User::WAGES_ACCOUNT_CODE_BASE,
               name: I18n.t("accounting.journal_entries.accounts.staff_accounts"),
               subtype: "staff", balance_cents: balance)
    end

    def profit_line(key, cents)
      return if cents.zero?

      Line.new(name: I18n.t("accounting.financial_statements.#{key}"), subtype: key, balance_cents: cents)
    end

    # Fixed asset lines were posted under the asset type's English name.
    def name_of(row)
      return row.account.name if row.account.treasury

      asset_type = ChartOfAccountsService::FIXED_ASSET_BASE_CODES.key(row.account.code)
      return I18n.t("accounting.fixed_assets.types.#{asset_type}") if asset_type

      JournalEntryService.account_display_name(row.account.code, row.account.name)
    end
  end
end
