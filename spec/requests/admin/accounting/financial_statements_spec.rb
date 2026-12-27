# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Accounting::FinancialStatements", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner)   { create(:user, :owner, company: company) }

  before { sign_in owner }

  # Reaches the presenter the view renders from, so a spec can assert on the
  # same numbers the page shows.
  def assigns_coa
    @request.env["action_controller.instance"].instance_variable_get(:@coa)
  end

  # ── Shared data ──────────────────────────────────────────────────────────

  let!(:cash) do
    Treasury.create!(name: "Cash", treasury_type: "cash_drawer",
                     balance_cents: 20_000, opening_balance_cents: 20_000, company: company)
  end

  let!(:income_cat) do
    IncomeCategory.create!(name: "POS Sales", category_type: "sales", company: company)
  end

  let!(:expense_cat) do
    ExpenseCategory.create!(name: "Rent", category_type: "rent", company: company)
  end

  let!(:income) do
    Income.create!(
      income_category: income_cat, amount_cents: 50_000,
      income_date: Date.current, description: "Test income",
      recurrence: "one_time", user: owner, treasury: cash,
      is_auto_generated: false, company: company
    )
  end

  let!(:expense) do
    Expense.create!(
      expense_category: expense_cat, amount_cents: 15_000,
      expense_date: Date.current, description: "Test expense",
      recurrence: "one_time", user: owner, treasury: cash,
      is_auto_generated: false, company: company
    )
  end

  # ── P&L ──────────────────────────────────────────────────────────────────

  describe "GET /admin/accounting/financial_statements/profit_loss" do
    it "returns 200" do
      get profit_loss_admin_accounting_financial_statements_path
      expect(response).to have_http_status(:ok)
    end

    it "defaults to year-to-date range" do
      get profit_loss_admin_accounting_financial_statements_path
      expect(response.body).to include(Date.current.year.to_s)
    end

    it "shows revenue lines" do
      get profit_loss_admin_accounting_financial_statements_path
      expect(response.body).to include("POS Sales")
    end

    it "shows expense lines" do
      get profit_loss_admin_accounting_financial_statements_path
      expect(response.body).to include("Rent")
    end

    it "respects the start_date / end_date params" do
      Income.create!(
        income_category: income_cat, amount_cents: 99_000,
        income_date: 1.year.from_now.to_date, description: "Future income",
        recurrence: "one_time", user: owner, treasury: cash,
        is_auto_generated: false, company: company
      )

      # Request only today's range — future income must not appear in revenue total
      get profit_loss_admin_accounting_financial_statements_path,
          params: { start_date: Date.current.to_s, end_date: Date.current.to_s }

      expect(response).to have_http_status(:ok)
      # The future income is excluded; only 50_000 is in range
      expect(response.body).not_to include("ج.م.1,490.00") # 50_000 + 99_000 / 100
    end

    it "shows net income" do
      get profit_loss_admin_accounting_financial_statements_path
      expect(response.body).to include("صافي الربح")
    end

    # The statements read the ledger, so emptying a source table is not enough —
    # journal entries are deliberately kept when their source is deleted (reversals,
    # not deletions, are how the ledger takes something back).
    context "when there is no revenue" do
      before do
        Income.destroy_all
        JournalEntry.where(id: JournalEntryLine.where(account_type: "revenue").select(:journal_entry_id)).destroy_all
      end

      it "shows the empty-revenue message" do
        get profit_loss_admin_accounting_financial_statements_path
        expect(response.body).to include(I18n.t("accounting.financial_statements.no_revenue"))
      end
    end

    context "when there are no expenses" do
      before do
        Expense.destroy_all
        JournalEntry.where(id: JournalEntryLine.where(account_type: "expense").select(:journal_entry_id)).destroy_all
      end

      it "shows the empty-expense message" do
        get profit_loss_admin_accounting_financial_statements_path
        expect(response.body).to include(I18n.t("accounting.financial_statements.no_expenses"))
      end
    end

    # The operating-expenses card is built from two conditional sub-sections
    # (payroll, other). "No expenses" must mean both are empty — not just one, or
    # a period with real rent would claim to have had no expenses at all.
    context "when one expense sub-section is empty but the other is not" do
      it "does not claim there were no expenses" do
        get profit_loss_admin_accounting_financial_statements_path

        expect(response.body).not_to include(I18n.t("accounting.financial_statements.no_expenses"))
        # The seeded rent expense is a non-payroll operating expense, so exactly
        # one of the two sub-sections has lines here.
        states = [assigns_coa.payroll_expense_lines.any?, assigns_coa.other_expense_lines.any?]
        expect(states).to include(false)
        expect(states).to include(true)
      end
    end

    context "PDF format" do
      it "returns a PDF file" do
        get profit_loss_admin_accounting_financial_statements_path(
          start_date: Date.current.beginning_of_year.to_s,
          end_date: Date.current.to_s,
          format: :pdf
        )
        expect(response).to have_http_status(:ok)
        expect(response.content_type).to eq("application/pdf")
        expect(response.body[0..3]).to eq("%PDF")
      end

      it "sets a descriptive filename" do
        get profit_loss_admin_accounting_financial_statements_path(
          start_date: "2026-01-01", end_date: "2026-07-17", format: :pdf
        )
        expect(response.headers["Content-Disposition"]).to include("profit_loss_2026-01-01_2026-07-17.pdf")
      end
    end
  end

  # ── Balance Sheet ─────────────────────────────────────────────────────────

  describe "GET /admin/accounting/financial_statements/balance_sheet" do
    it "returns 200" do
      get balance_sheet_admin_accounting_financial_statements_path
      expect(response).to have_http_status(:ok)
    end

    it "shows asset lines" do
      get balance_sheet_admin_accounting_financial_statements_path
      expect(response.body).to include("Cash")
    end

    it "shows total assets" do
      get balance_sheet_admin_accounting_financial_statements_path
      expect(response.body).to include(I18n.t("accounting.financial_statements.total_assets"))
    end

    it "shows the equity section" do
      get balance_sheet_admin_accounting_financial_statements_path
      expect(response.body).to include(I18n.t("accounting.financial_statements.equity"))
    end

    it "accepts an as_of param" do
      get balance_sheet_admin_accounting_financial_statements_path,
          params: { as_of: "2026-06-30" }
      expect(response).to have_http_status(:ok)
    end

    it "shows the liabilities + equity balance check row" do
      get balance_sheet_admin_accounting_financial_statements_path
      expect(response.body).to include(I18n.t("accounting.financial_statements.liabilities_plus_equity"))
    end

    it "opens an account's figure in the general ledger, ending on the same date" do
      entry = JournalEntry.create!(
        company: company, created_by: owner, date: Date.new(2026, 7, 15), description: "Loan received",
        entry_number: JournalEntry.next_entry_number(company.id),
        lines_attributes: [
          { account_code: cash.to_account.code, account_name: cash.name, account_type: "asset",
            treasury_id: cash.id, debit_cents: 77_700, credit_cents: 0 },
          { account_code: 2150, account_name: "Bank Loan", account_type: "liability", debit_cents: 0, credit_cents: 77_700 }
        ]
      )

      get balance_sheet_admin_accounting_financial_statements_path(as_of: entry.date)

      hrefs = Nokogiri::HTML(response.body).css("a").select { |a| a.text == "777.00" }.map { |a| a["href"] }
      range = { start_date: "2026-01-01", end_date: "2026-07-15", transient_range: 1 }
      expect(hrefs).to eq(["t:#{cash.id}", "c:2150"].map { |key|
        general_ledger_admin_accounting_ledger_reports_path(range.merge(account: key))
      })
    end

    context "PDF format" do
      it "returns a PDF file" do
        get balance_sheet_admin_accounting_financial_statements_path(
          as_of: Date.current.to_s, format: :pdf
        )
        expect(response).to have_http_status(:ok)
        expect(response.content_type).to eq("application/pdf")
        expect(response.body[0..3]).to eq("%PDF")
      end

      it "sets a descriptive filename" do
        get balance_sheet_admin_accounting_financial_statements_path(
          as_of: "2026-07-17", format: :pdf
        )
        expect(response.headers["Content-Disposition"]).to include("balance_sheet_2026-07-17.pdf")
      end
    end
  end

  # ── Cash Flow ─────────────────────────────────────────────────────────────

  describe "GET /admin/accounting/financial_statements/cash_flow" do
    it "returns 200" do
      get cash_flow_admin_accounting_financial_statements_path
      expect(response).to have_http_status(:ok)
    end

    it "shows the three section headings" do
      get cash_flow_admin_accounting_financial_statements_path
      expect(response.body).to include(I18n.t("accounting.cash_flow.operating_activities"))
      expect(response.body).to include(I18n.t("accounting.cash_flow.investing_activities"))
      expect(response.body).to include(I18n.t("accounting.cash_flow.financing_activities"))
    end

    it "shows the ending balance" do
      get cash_flow_admin_accounting_financial_statements_path
      expect(response.body).to include(I18n.t("accounting.cash_flow.ending_balance"))
    end

    it "defaults to year-to-date" do
      get cash_flow_admin_accounting_financial_statements_path
      expect(response.body).to include(Date.current.year.to_s)
    end

    context "PDF format" do
      it "returns a valid PDF" do
        get cash_flow_admin_accounting_financial_statements_path(
          start_date: Date.current.beginning_of_year.to_s,
          end_date: Date.current.to_s,
          format: :pdf
        )
        expect(response).to have_http_status(:ok)
        expect(response.content_type).to eq("application/pdf")
        expect(response.body[0..3]).to eq("%PDF")
      end

      it "sets a descriptive filename" do
        get cash_flow_admin_accounting_financial_statements_path(
          start_date: "2026-01-01", end_date: "2026-07-17", format: :pdf
        )
        expect(response.headers["Content-Disposition"]).to include("cash_flow_2026-01-01_2026-07-17.pdf")
      end
    end
  end

  # ── PDF text ──────────────────────────────────────────────────────────────

  describe "Arabic in the PDFs" do
    # What Prawn is asked to draw. Its font cannot join letters itself, so the
    # text has to arrive joined and in right-to-left order.
    def drawn_text
      drawn = []
      allow_any_instance_of(Prawn::Document).to receive(:draw_text!).and_wrap_original do |original, text, options|
        drawn << text
        original.call(text, options)
      end
      yield
      drawn.join(" ")
    end

    around { |example| I18n.with_locale(:ar) { example.run } }

    {
      profit_loss: "accounting.financial_statements.profit_loss_title",
      balance_sheet: "accounting.financial_statements.balance_sheet_title",
      cash_flow: "accounting.cash_flow.title"
    }.each do |report, title|
      it "joins and orders the letters on the #{report} PDF" do
        text = drawn_text do
          get public_send("#{report}_admin_accounting_financial_statements_path", format: :pdf, locale: :ar)
        end

        expect(response.body[0..3]).to eq("%PDF")
        shaped = Printing::Escpos::Bidi.visual_for_print(I18n.t(title, locale: :ar))
        expect(text).to include(shaped)
        expect(text).not_to include(I18n.t(title, locale: :ar))
      end
    end
  end

  # ── Auth ──────────────────────────────────────────────────────────────────

  describe "access control" do
    before { sign_out owner }

    it "redirects unauthenticated requests to sign in" do
      get profit_loss_admin_accounting_financial_statements_path
      expect(response).to redirect_to(new_user_session_path)
    end

    it "redirects balance sheet for unauthenticated users" do
      get balance_sheet_admin_accounting_financial_statements_path
      expect(response).to redirect_to(new_user_session_path)
    end
  end
end
