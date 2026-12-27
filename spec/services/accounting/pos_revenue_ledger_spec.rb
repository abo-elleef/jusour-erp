# frozen_string_literal: true

require "rails_helper"

# The reconciliation harness for C1: a full trading day pushed through the ledger,
# asserting that revenue is recognised once, tax becomes a liability, the float is a
# transfer rather than income, and the sales clearing account tells the truth about
# what has and hasn't been banked.
RSpec.describe "POS revenue reaches the ledger" do
  include ActiveSupport::Testing::TimeHelpers

  # Pinned to the middle of a trading day. A business day runs from its start hour
  # (06:00 by default), so between midnight and that hour the calendar date and the
  # business date are different days — and every assertion here depends on orders
  # rung "now" belonging to the day being posted. Unpinned, the whole file passed in
  # the afternoon and failed at 02:00.
  around { |example| travel_to(Time.zone.local(2026, 6, 10, 12, 0, 0)) { example.run } }

  let(:company) { create(:company) }
  let(:user) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }
  # The day an order rung now belongs to, not the calendar date — the business
  # day is what `record_daily_sales!` scopes by, so deriving it the same way
  # keeps the spec and the service in agreement whatever the start hour is set to.
  let(:business_date) { BusinessDay.for(Time.current, location: location) }

  let!(:drawer) do
    Treasury.create!(company: company, name: "Register 1", treasury_type: "cash_drawer",
      opening_balance_cents: 0, balance_cents: 0)
  end
  let!(:safe) do
    Treasury.create!(company: company, name: "Main Safe", treasury_type: "safe",
      opening_balance_cents: 100_000, balance_cents: 100_000)
  end

  before { Current.company = company }

  def ledger(code)
    lines = JournalEntryLine.joins(:journal_entry)
      .where(journal_entries: { company_id: company.id }, account_code: code)
    lines.sum(:debit_cents).to_i - lines.sum(:credit_cents).to_i
  end

  def create_order(subtotal:, tax: 0, discount: 0, tip: 0)
    Order.create!(company: company, user: user, location: location, order_type: "pickup",
      status: "completed", subtotal_cents: subtotal, discount_cents: discount,
      tax_cents: tax, tip_cents: tip, total_cents: subtotal - discount + tax + tip)
  end

  def post_day!
    Accounting::JournalEntryService.record_daily_sales!(
      location: location, business_date: business_date, user: user
    )
  end

  describe "the day's sales entry" do
    it "recognises revenue net of tax and books the tax as a liability" do
      create_order(subtotal: 100_000, tax: 14_000, discount: 10_000)
      post_day!

      expect(ledger(Accounting::JournalEntryService::SALES_REVENUE_CODE)).to eq(-90_000)
      expect(ledger(Accounting::JournalEntryService::TAX_PAYABLE_CODE)).to eq(-14_000)
      expect(ledger(Accounting::JournalEntryService::SALES_CLEARING_CODE)).to eq(104_000)
    end

    it "takes the day's orders by business date, so a manual day open past the cutoff keeps its late sales" do
      # Rung tomorrow at noon while the branch was still on today's operating day.
      late = create_order(subtotal: 30_000)
      late.update_columns(created_at: 1.day.from_now, placed_at: 1.day.from_now, business_date: business_date)
      create_order(subtotal: 20_000)
      post_day!

      expect(ledger(Accounting::JournalEntryService::SALES_REVENUE_CODE)).to eq(-50_000)
    end

    it "credits nothing to equity" do
      create_order(subtotal: 50_000)
      post_day!

      expect(ledger(Accounting::JournalEntryService::EQUITY_CODE)).to eq(0)
    end

    it "balances" do
      create_order(subtotal: 100_000, tax: 14_000, tip: 5_000)
      post_day!

      entry = JournalEntry.where(company: company).last
      expect(entry.lines.sum(:debit_cents))
        .to eq(entry.lines.sum(:credit_cents))
    end

    it "does not recognise delivery fees — they are the driver's money" do
      Order.create!(company: company, user: user, location: location, order_type: "delivery",
        status: "completed", subtotal_cents: 40_000, discount_cents: 0, tax_cents: 0, tip_cents: 0,
        delivery_fee_cents: 2_500, total_cents: 42_500)
      post_day!

      expect(ledger(Accounting::JournalEntryService::SALES_REVENUE_CODE)).to eq(-40_000)
      expect(ledger(Accounting::JournalEntryService::SALES_CLEARING_CODE)).to eq(40_000)
    end

    it "is idempotent — re-posting the same day replaces it" do
      create_order(subtotal: 100_000)
      post_day!
      expect { post_day! }.not_to change { ledger(Accounting::JournalEntryService::SALES_REVENUE_CODE) }
      expect(JournalEntry.where(company: company).count).to eq(1)
    end

    it "posts nothing for a day with no completed orders" do
      expect { post_day! }.not_to change(JournalEntry, :count)
    end

    it "ignores orders that were never completed" do
      create_order(subtotal: 100_000).update!(status: "cancelled")
      post_day!

      expect(JournalEntry.where(company: company).count).to eq(0)
    end
  end

  describe "the float" do
    it "moves between treasuries without touching revenue or equity" do
      session = CashDrawerSession.create!(company: company, user: user, treasury: drawer,
        float_source_treasury: safe, location: location, session_date: business_date,
        opening_float_cents: 10_000, status: "open")
      Accounting::TreasuryLedgerService.sync_drawer_open!(session)

      expect(drawer.reload.balance_cents).to eq(10_000)
      expect(safe.reload.balance_cents).to eq(90_000)
      expect(ledger(Accounting::JournalEntryService::EQUITY_CODE)).to eq(0)
      expect(ledger(Accounting::JournalEntryService::SALES_REVENUE_CODE)).to eq(0)
    end
  end

  describe "a full day, cash only" do
    it "clears to zero once the takings are banked" do
      create_order(subtotal: 40_000)

      session = CashDrawerSession.create!(company: company, user: user, treasury: drawer,
        float_source_treasury: safe, location: location, session_date: business_date,
        opening_float_cents: 10_000, status: "open")
      Accounting::TreasuryLedgerService.sync_drawer_open!(session)

      post_day!

      # Counted at close = float + the day's cash takings, nothing missing.
      session.update!(counted_cash_cents: 50_000, status: "reconciled")
      Accounting::TreasuryLedgerService.sync_drawer_reconcile!(session)

      expect(ledger(Accounting::JournalEntryService::SALES_CLEARING_CODE)).to eq(0)
      expect(ledger(Accounting::JournalEntryService::SALES_REVENUE_CODE)).to eq(-40_000)
      # The float came back out of the safe and the takings went in on top of it.
      expect(drawer.reload.balance_cents).to eq(50_000)
      expect(safe.reload.balance_cents).to eq(90_000)
    end

    it "leaves the shortfall visible in sales clearing when the drawer is short" do
      create_order(subtotal: 40_000)

      session = CashDrawerSession.create!(company: company, user: user, treasury: drawer,
        float_source_treasury: safe, location: location, session_date: business_date,
        opening_float_cents: 10_000, status: "open")
      Accounting::TreasuryLedgerService.sync_drawer_open!(session)
      post_day!

      # 100.00 short.
      session.update!(counted_cash_cents: 40_000, status: "reconciled")
      Accounting::TreasuryLedgerService.sync_drawer_reconcile!(session)

      expect(ledger(Accounting::JournalEntryService::SALES_CLEARING_CODE)).to eq(10_000)
    end
  end

  describe "a closed drawer counted again" do
    it "keeps one entry per wallet, equal to what the wallet received" do
      wallets = { "instapay" => 30_000, "vodafone_cash" => 20_000 }.to_h do |method, cents|
        wallet = Treasury.create!(company: company, name: method, treasury_type: "mobile_wallet",
          opening_balance_cents: 0, balance_cents: 0)
        PaymentMethodTreasury.create!(company: company, payment_method: method, treasury: wallet)
        [wallet, [method, cents]]
      end
      session = CashDrawerSession.create!(company: company, user: user, treasury: drawer,
        location: location, session_date: business_date, opening_float_cents: 0, status: "open")
      wallets.each_value do |method, cents|
        create(:payment, order: create_order(subtotal: cents), payment_method: method,
          amount_cents: cents, cash_drawer_session: session)
      end
      post_day!

      3.times { Accounting::CashReconciliationService.new(session.reload).reconcile!(0, by: user) }

      expect(JournalEntry.for_source(session).where("description LIKE ?", "%[online]").count).to eq(2)
      wallets.each do |wallet, (_method, cents)|
        lines = JournalEntryLine.where(treasury: wallet)
        expect(lines.sum(:debit_cents) - lines.sum(:credit_cents)).to eq(cents)
        expect(wallet.reload.balance_cents).to eq(cents)
      end
      expect(ledger(Accounting::JournalEntryService::SALES_CLEARING_CODE)).to eq(0)
    end
  end

  describe "a delivery paid in cash, the driver keeping the fee" do
    it "clears to zero, with the fee in neither revenue nor the drawer" do
      session = CashDrawerSession.create!(company: company, user: user, treasury: drawer,
        float_source_treasury: safe, location: location, session_date: business_date,
        opening_float_cents: 10_000, status: "open")
      Accounting::TreasuryLedgerService.sync_drawer_open!(session)

      order = Order.create!(company: company, user: user, location: location, order_type: "delivery",
        delivery_address: "12 Nile St", status: "completed", subtotal_cents: 40_000, discount_cents: 0,
        tax_cents: 0, tip_cents: 0, delivery_fee_cents: 2_500, total_cents: 42_500,
        delivery_fee_drawer_session: session)
      create(:payment, order: order, payment_method: "cash", amount_cents: 42_500, cash_drawer_session: session)
      post_day!

      expected = Accounting::CashReconciliationService.new(session).compute_expected!
      expect(expected).to eq(50_000) # float + the food; the driver kept the 25.00

      session.update!(counted_cash_cents: expected, status: "reconciled")
      Accounting::TreasuryLedgerService.sync_drawer_reconcile!(session)

      expect(ledger(Accounting::JournalEntryService::SALES_CLEARING_CODE)).to eq(0)
      expect(ledger(Accounting::JournalEntryService::SALES_REVENUE_CODE)).to eq(-40_000)
      expect(drawer.reload.balance_cents).to eq(50_000)
    end
  end

  describe "a delivery on an area's offer, the restaurant covering the discount" do
    def deliver_on_offer!(fee:, discount:, method: "cash")
      session = CashDrawerSession.create!(company: company, user: user, treasury: drawer,
        float_source_treasury: safe, location: location, session_date: business_date,
        opening_float_cents: 10_000, status: "open")
      Accounting::TreasuryLedgerService.sync_drawer_open!(session)
      order = Order.create!(company: company, user: user, location: location, order_type: "delivery",
        delivery_address: "12 Nile St", status: "completed", subtotal_cents: 40_000, discount_cents: 0,
        tax_cents: 0, tip_cents: 0, delivery_fee_cents: fee, delivery_fee_discount_cents: discount,
        total_cents: 40_000 + fee)
      create(:payment, order: order, payment_method: method, amount_cents: 40_000 + fee, cash_drawer_session: session)
      post_day!
      expected = Accounting::CashReconciliationService.new(session).compute_expected!
      session.update!(counted_cash_cents: expected, status: "reconciled")
      Accounting::TreasuryLedgerService.sync_drawer_reconcile!(session)
      expected
    end

    it "pays the driver in full and books the discount as delivery expense" do
      expect(deliver_on_offer!(fee: 1_000, discount: 2_000)).to eq(48_000) # float + 410 - 30 to the driver

      expect(ledger(Accounting::JournalEntryService::SALES_CLEARING_CODE)).to eq(0)
      expect(ledger(Accounting::JournalEntryService::SALES_REVENUE_CODE)).to eq(-40_000)
      expect(ledger(5700)).to eq(2_000)
    end

    it "pays the driver when delivery was free for the customer" do
      expect(deliver_on_offer!(fee: 0, discount: 3_000)).to eq(47_000)
      expect(ledger(Accounting::JournalEntryService::SALES_CLEARING_CODE)).to eq(0)
      expect(ledger(5700)).to eq(3_000)
    end

    it "does not double the expense when the day is posted again" do
      deliver_on_offer!(fee: 1_000, discount: 2_000)
      post_day!
      expect(ledger(5700)).to eq(2_000)
    end

    it "leaves nothing unexplained between profit and cash" do
      residual = -> { Accounting::ProfitVsCashService.new(start_date: business_date - 1, end_date: Date.current + 1).residual_cents }
      before = residual.call
      deliver_on_offer!(fee: 1_000, discount: 2_000)
      expect(residual.call).to eq(before)
    end
  end

  describe "card takings" do
    it "are recognised as revenue even though no drawer session ever sees them" do
      create_order(subtotal: 75_000)
      post_day!

      expect(ledger(Accounting::JournalEntryService::SALES_REVENUE_CODE)).to eq(-75_000)
      # Still unbanked: nothing has cleared it yet.
      expect(ledger(Accounting::JournalEntryService::SALES_CLEARING_CODE)).to eq(75_000)
    end
  end
end
