# frozen_string_literal: true

require "rails_helper"

# Paid-outs (مصروف من الدرج): cash paid out of a drawer during the shift, such
# as rent. Each is an expense in its own category; the drawer's expected cash is
# lower by it, so it is not a shortage. The drawer still ends at zero, the safe
# at what was counted, and sales clearing gets every pound of cash sales.
RSpec.describe "Drawer paid-outs", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveSupport::Testing::TimeHelpers

  around { |example| travel_to(Time.zone.local(2026, 6, 10, 14, 0, 0)) { example.run } }

  let(:company) { create(:company) }
  let!(:branch) { create(:location, company: company, name: "Cafe") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:cashier) { create(:user, company: company, role: "cashier", name: "Sayed") }
  let!(:till) do
    Treasury.create!(company: company, name: "Till", treasury_type: "cash_drawer",
                     balance_cents: 0, opening_balance_cents: 0)
  end
  let!(:safe) do
    Treasury.create!(company: company, name: "Safe", treasury_type: "safe",
                     balance_cents: 100_000, opening_balance_cents: 100_000)
  end
  let!(:rent) { ExpenseCategory.create!(name: "Rent", category_type: "rent", position: 1, company: company) }

  before do
    Current.company = company
    branch.update!(deposit_treasury: safe)
    cashier.update!(assigned_treasury: till)
  end

  def drawer
    Current.company = company
    CashDrawerSession.find_by!(user: cashier)
  end

  # Opens with a float of 100 from the safe and takes 50 in cash → expected 150.
  def open_drawer_with_sales!
    sign_in cashier
    post open_drawer_pos_shift_path, params: { opening_float: "100.00" }
    Current.company = company
    order = create(:order, user: cashier, company: company, location: branch, status: "completed")
    create(:payment, order: order, amount_cents: 5_000, status: "completed", payment_method: "cash",
                     processed_by_user: cashier, cash_drawer_session_id: drawer.id)
  end

  def add_paid_out_at_pos!(amount: "30", description: "June rent")
    post pos_shift_paid_outs_path,
         params: { expense: { expense_category_id: rent.id, amount_pounds: amount, description: description } }
    Current.company = company
  end

  def account_balance(code)
    lines = JournalEntryLine.joins(:journal_entry)
                            .where(journal_entries: { company_id: company.id }, account_code: code)
    lines.sum(:debit_cents) - lines.sum(:credit_cents)
  end

  def custom_user(key, *permissions)
    role = Role.create!(company: company, name: key.humanize, key: key, permissions: permissions)
    create(:user, company: company, role: "custom", role_id: role.id)
  end

  describe "the cashier, on their open drawer" do
    before do
      open_drawer_with_sales!
      add_paid_out_at_pos!
    end

    it "keeps its voucher from being voided on its own" do
      voucher = drawer.paid_out_expenses.sole.payment_allocations.sole.payment
      expect(VoucherPolicy.new(owner, voucher).destroy?).to be(false)

      sign_in owner
      delete admin_accounting_voucher_path(voucher)
      Current.company = company
      expect(voucher.reload).not_to be_voided
    end

    it "records an expense in the picked category, paid from the drawer, linked to it" do
      expense = drawer.paid_out_expenses.sole

      expect(expense).to have_attributes(expense_category: rent, treasury: till, amount_cents: 3_000,
                                         description: "June rent", expense_date: Date.current,
                                         location: branch, user: cashier, is_auto_generated: false,
                                         source_record: nil)
      expect(till.reload.balance_cents).to eq(10_000 - 3_000)
    end

    it "lowers the expected cash by the paid-out" do
      summary = Accounting::SessionSalesSummary.for_session(drawer)

      expect(summary.paid_out_cents).to eq(3_000)
      expect(summary.expected_cash_cents).to eq(12_000)
      expect(drawer.expected_cash_cents).to eq(12_000)
    end

    it "shows the paid-out on the count screen" do
      get count_pos_shift_path

      expect(response.body).to include("June rent", I18n.t("pos.shift.paid_outs"))
    end

    context "when the drawer is counted with the rent gone" do
      before do
        patch reconcile_pos_shift_path, params: { counted_cash: "120.00" }
        Current.company = company
      end

      it "reads no shortage" do
        expect(drawer).to have_attributes(expected_cash_cents: 12_000, counted_cash_cents: 12_000, variance_cents: 0)
        expect(drawer.shortage_voucher).to be_nil
        expect(drawer.variance_expenses).to be_empty
      end

      it "empties the drawer and leaves the safe holding what was counted" do
        expect(till.reload.balance_cents).to eq(0)
        # Lent the float of 100 at open, got 120 back at close.
        expect(safe.reload.balance_cents).to eq(100_000 - 10_000 + 12_000)
      end

      it "clears all the cash sales and charges the rent to its own account" do
        expect(account_balance(1160)).to eq(-5_000)
        expect(account_balance(rent.account_code)).to eq(3_000)
        expect(account_balance(till.account_code)).to eq(till.reload.balance_cents)
        expect(account_balance(safe.account_code)).to eq(safe.reload.balance_cents - 100_000) # opening balance is not journaled here
      end

      it "leaves the paid-out in place when the over/short is re-synced" do
        Accounting::DrawerVarianceDocuments.sync!(drawer, by: owner)

        expect(drawer.paid_out_expenses.count).to eq(1)
      end
    end

    it "can be removed while the drawer is open, putting the expected cash back" do
      delete pos_shift_paid_out_path(drawer.paid_out_expenses.sole)
      Current.company = company

      expect(drawer.paid_out_expenses).to be_empty
      expect(drawer.expected_cash_cents).to eq(15_000)
      expect(till.reload.balance_cents).to eq(10_000)
      expect(account_balance(rent.account_code)).to eq(0)
    end
  end

  describe "the category" do
    before { open_drawer_with_sales! }

    it "cannot be the branch's cash-short category, which would make it a shortage again" do
      cash_short = branch.cash_short_expense_category!

      post pos_shift_paid_outs_path,
           params: { expense: { expense_category_id: cash_short.id, amount_pounds: "30", description: "June rent" } }
      Current.company = company

      expect(drawer.paid_out_expenses).to be_empty
      expect(Accounting::DrawerPaidOuts.categories).to include(rent)
      expect(Accounting::DrawerPaidOuts.categories).not_to include(cash_short)
    end
  end

  describe "editing it as an ordinary expense" do
    before do
      open_drawer_with_sales!
      add_paid_out_at_pos!
    end

    it "is refused, so the drawer cannot drift from it" do
      expense = drawer.paid_out_expenses.sole

      expect(ExpensePolicy.new(owner, expense).update?).to be false
      expect(ExpensePolicy.new(owner, expense).destroy?).to be false
    end
  end

  describe "on a drawer already closed short" do
    let(:closer) { custom_user("closer", "accounting:day_close", "accounting:view") }

    before do
      open_drawer_with_sales!
      # The cashier paid the rent but nobody recorded it: the drawer reads 30 short.
      patch reconcile_pos_shift_path, params: { counted_cash: "120.00" }
      Current.company = company
    end

    it "starts with a shortage voucher on the cashier" do
      expect(drawer.shortage_voucher).to have_attributes(amount_cents: 3_000)
      expect(account_balance(cashier.account_code)).to eq(3_000)
    end

    it "is not open to the cashier any more" do
      post pos_shift_paid_outs_path,
           params: { expense: { expense_category_id: rent.id, amount_pounds: "30", description: "June rent" } }
      Current.company = company

      expect(drawer.paid_out_expenses).to be_empty
    end

    context "when a day-close manager records the paid-out" do
      before do
        sign_in closer
        post admin_accounting_cash_drawer_paid_outs_path(drawer),
             params: { expense: { expense_category_id: rent.id, amount_pounds: "30", description: "June rent" } }
        Current.company = company
      end

      it "re-syncs the drawer on the same count: no shortage, no voucher" do
        expect(drawer).to have_attributes(expected_cash_cents: 12_000, counted_cash_cents: 12_000, variance_cents: 0)
        expect(drawer.shortage_voucher).to be_nil
        expect(Voucher.where(purpose: Voucher::CASH_SHORTAGE).sole).to be_voided
        expect(account_balance(cashier.account_code)).to eq(0)
      end

      it "keeps the drawer at zero and the safe at what was counted" do
        expect(till.reload.balance_cents).to eq(0)
        expect(safe.reload.balance_cents).to eq(100_000 - 10_000 + 12_000)
        expect(account_balance(1160)).to eq(-5_000)
        expect(account_balance(rent.account_code)).to eq(3_000)
      end

      it "keeps when and by whom the drawer was closed" do
        expect(drawer.closed_by).to eq(cashier)
      end

      it "brings the shortage back when the paid-out is removed" do
        delete admin_accounting_cash_drawer_paid_out_path(drawer, drawer.paid_out_expenses.sole)
        Current.company = company

        expect(drawer).to have_attributes(expected_cash_cents: 15_000, variance_cents: -3_000)
        expect(drawer.shortage_voucher).to have_attributes(amount_cents: 3_000)
        expect(till.reload.balance_cents).to eq(0)
        expect(safe.reload.balance_cents).to eq(100_000 - 10_000 + 12_000)
        expect(account_balance(rent.account_code)).to eq(0)
      end

      it "re-syncs a changed amount" do
        patch admin_accounting_cash_drawer_paid_out_path(drawer, drawer.paid_out_expenses.sole),
              params: { expense: { expense_category_id: rent.id, amount_pounds: "20", description: "June rent" } }
        Current.company = company

        expect(drawer).to have_attributes(expected_cash_cents: 13_000, variance_cents: -1_000)
        expect(drawer.shortage_voucher).to have_attributes(amount_cents: 1_000)
        expect(till.reload.balance_cents).to eq(0)
        expect(safe.reload.balance_cents).to eq(100_000 - 10_000 + 12_000)
        expect(account_balance(rent.account_code)).to eq(2_000)
      end
    end

    it "is refused once the cashier's payroll for the month is finalized" do
      PayrollSnapshot.create!(company: company, user: cashier, finalized_by: owner,
                              payroll_month: Date.current.beginning_of_month, finalized_at: Time.current)
      sign_in closer
      voucher = drawer.shortage_voucher

      post admin_accounting_cash_drawer_paid_outs_path(drawer),
           params: { expense: { expense_category_id: rent.id, amount_pounds: "30", description: "June rent" } }
      Current.company = company

      expect(flash[:alert]).to eq(I18n.t("flash.accounting.drawer_paid_out_payroll_finalized", name: "Sayed"))
      expect(drawer.paid_out_expenses).to be_empty
      expect(voucher.reload).not_to be_voided
      expect(drawer.variance_cents).to eq(-3_000)
    end

    it "is not open to the cashier once their drawer is closed" do
      expect(CashDrawerSessionPolicy.new(cashier, drawer).manage_paid_outs?).to be false
    end
  end

  describe "the day totals" do
    before do
      open_drawer_with_sales!
      add_paid_out_at_pos!
      patch reconcile_pos_shift_path, params: { counted_cash: "120.00" }
      Current.company = company
    end

    it "take the paid-outs out of the net takings" do
      _rows, totals = Accounting::DrawerDayReport.call(date: Date.current)

      expect(totals.paid_out_cents).to eq(3_000)
      expect(totals.net_takings_cents).to eq(5_000 - 3_000)
      expect(totals.actual_takings_cents).to eq(2_000)
    end

    it "print them on the day receipt" do
      sign_in owner
      get admin_accounting_cash_drawer_index_path(date: Date.current, print: "receipt")

      expect(response.body).to include(I18n.t("accounting.cash_drawer.paid_outs.title"))
    end
  end
end
