# frozen_string_literal: true

require "rails_helper"

# A driver brings a cash order back after the drawer that took his money was closed.
# He gets back the food money he handed in, the closed drawer keeps the figures it
# was signed on, and a recount does not charge the cashier for the refund.
RSpec.describe "Orders returned after their drawer closed", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveSupport::Testing::TimeHelpers

  around { |example| travel_to(Time.zone.local(2026, 6, 10, 14, 0, 0)) { example.run } }

  let(:company) { create(:company) }
  let!(:branch) { create(:location, company: company).tap { |l| l.update!(void_orders_pin: "135790") } }
  let(:owner) { create(:user, :owner, company: company) }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let!(:till) { treasury("Till", "cash_drawer") }
  let!(:safe) { treasury("Safe", "safe") }
  let!(:other_safe) { treasury("Other safe", "safe") }
  let!(:drawer) do
    CashDrawerSession.create!(company: company, user: cashier, treasury: till, location: branch,
                              session_date: BusinessDay.today(location: branch), opening_float_cents: 0,
                              status: "open", deposit_treasury: safe)
  end
  let(:menu_item) { create(:menu_item, company: company) }
  let!(:late) { paid_order(food: 48_000, fee: 2_000) }

  before do
    Current.company = company
    paid_order(food: 100_000)
    count_drawer(148_000)
    sign_in owner
  end

  def treasury(name, type)
    Treasury.create!(company: company, name: name, treasury_type: type, balance_cents: 0, opening_balance_cents: 0)
  end

  def paid_order(food:, fee: 0, method: "cash")
    Current.company = company
    order = create(:order, user: cashier, company: company, location: branch, status: "submitted",
                           order_type: fee.positive? ? "delivery" : "pickup", delivery_address: "12 Nile St")
    create(:order_item, order: order, menu_item: menu_item, quantity: 1, unit_price_cents: food)
    order.update!(delivery_fee_cents: fee)
    order.recalculate_totals!
    create(:payment, order: order.reload, company: company, amount_cents: order.total_cents, status: "completed",
                     payment_method: method, processed_by_user: cashier, cash_drawer_session_id: drawer.id)
    order.reload.update_columns(status: "completed")
    order
  end

  def service = Accounting::CashReconciliationService.new(drawer.reload)

  def count_drawer(cents)
    service.compute_expected!
    service.recount!(cents, by: owner)
  end

  def void_late!(from: safe, **extra)
    post void_admin_order_path(late), params: { refund_treasury_id: from.id, pin: "135790", **extra }
    Current.company = company
    expect(late.reload).to be_cancelled
  end

  # The admin's count page, then its form.
  def recount_in_admin(amount)
    get count_admin_accounting_cash_drawer_path(drawer)
    expect(response).to have_http_status(:ok)
    patch reconcile_admin_accounting_cash_drawer_path(drawer), params: { counted_cash: amount }
    Current.company = company
    drawer.reload
  end

  def slip_text
    printer = Printer.new(paper_width: "80mm")
    builder = Printing::Escpos::DrawerCloseBuilder.new(drawer.reload, printer: printer)
    document = instance_double(Printing::Escpos::Document).as_null_object
    rows = []
    allow(document).to receive(:row) { |label, value| rows << [label, value] }
    builder.send(:compose, document)
    rows
  end

  it "refunds what the driver paid, not the fee he kept" do
    get admin_order_path(late)
    expect(response.body).to include(I18n.t("admin.orders.refund_driver_fee_kept", amount: "20.00"))

    void_late!

    expect(late.refund_vouchers.sole.amount_cents).to eq(48_000)
    expect(safe.reload.balance_cents).to eq(100_000)
    clearing = JournalEntryLine.joins(:journal_entry)
                               .where(journal_entries: { company_id: company.id, source_record_type: "Voucher" })
                               .where(account_code: Accounting::JournalEntryService::SALES_CLEARING_CODE)
    expect(clearing.sum(:debit_cents)).to eq(48_000)
  end

  it "keeps the closed drawer's figures and prints the return on its own line" do
    void_late!

    summary = Accounting::SessionSalesSummary.for_session(drawer.reload)
    expect(summary.driver_payout_cents).to eq(2_000)
    expect(summary.expected_cash_cents).to eq(148_000)
    expect(summary.cash_in_hand_cents).to eq(100_000)

    rows = slip_text
    expect(rows).to include([I18n.t("printing.drawer_close.expected"), "1,480.00"],
                            [I18n.t("printing.drawer_close.variance"), "0.00"],
                            [I18n.t("printing.drawer_close.returned_order", number: late.display_number), "-480.00"],
                            [I18n.t("printing.drawer_close.cash_after_returns"), "1,000.00"])
  end

  it "does not read the refund as a shortage on a recount" do
    void_late!
    recount_in_admin("1000")

    expect(drawer).to have_attributes(expected_cash_cents: 148_000, counted_cash_cents: 148_000,
                                      variance_cents: 0, shortage_voucher_id: nil)
    expect(safe.reload.balance_cents).to eq(100_000)
  end

  it "still charges a real shortage found on that recount" do
    void_late!
    recount_in_admin("990")

    expect(drawer.variance_cents).to eq(-1_000)
    expect(drawer.shortage_voucher.amount_cents).to eq(1_000)
    expect(safe.reload.balance_cents).to eq(99_000)
  end

  it "comes out right when the drawer is reopened after the void" do
    void_late!
    post reopen_admin_accounting_cash_drawer_path(drawer), params: { reason: "Returned order" }
    expect(drawer.reload).to be_open
    recount_in_admin("1000")

    expect(drawer.variance_cents).to eq(0)
    expect(safe.reload.balance_cents).to eq(100_000)
  end

  it "comes out right when the drawer is reopened before the void" do
    post reopen_admin_accounting_cash_drawer_path(drawer), params: { reason: "Returned order" }
    void_late!
    recount_in_admin("1000")

    expect(late.refund_vouchers).to be_empty
    expect(drawer).to have_attributes(expected_cash_cents: 100_000, counted_cash_cents: 100_000, variance_cents: 0)
    expect(safe.reload.balance_cents).to eq(100_000)
  end

  it "leaves the count alone when the refund came from another treasury" do
    void_late!(from: other_safe)
    recount_in_admin("1480")

    expect(drawer.variance_cents).to eq(0)
    expect(safe.reload.balance_cents).to eq(148_000)
    expect(other_safe.reload.balance_cents).to eq(-48_000)
  end

  it "shows the return on the drawer page, the day page, its receipt and the CSV" do
    void_late!
    title = I18n.t("accounting.cash_drawer.returns.title")
    day = { date: drawer.session_date }

    get admin_accounting_cash_drawer_path(drawer)
    expect(response.body).to include(title, late.refund_vouchers.sole.number)
    get admin_accounting_cash_drawer_index_path(day)
    expect(response.body).to include(title)
    get admin_accounting_cash_drawer_index_path(day.merge(print: "receipt"))
    expect(response.body).to include(title, "1,000.00")
    get admin_accounting_cash_drawer_index_path(day.merge(format: :csv))
    expect(response.body.force_encoding("UTF-8")).to include("#{title},-480.00")
  end

  describe "a wallet order" do
    let!(:late) { paid_order(food: 48_000, fee: 2_000, method: "instapay") }

    it "is refunded in full" do
      expect(late.closed_drawer_refund_cents).to eq(50_000)
    end
  end

  describe "the food" do
    let(:ingredient) { create(:ingredient, company: company) }

    before do
      Recipe.create!(menu_item: menu_item, ingredient: ingredient, quantity_used: 3, unit: ingredient.unit)
      StockAdjustment.create!(ingredient: ingredient, user: owner, location: branch, quantity_delta: 10,
                              adjustment_type: "manual_add", maintain_batches: true)
      Inventory::DeductStockService.new(late.reload).call
    end

    def on_hand = IngredientLocation.find_by!(ingredient: ingredient, location: branch).quantity_on_hand.to_d

    it "goes back to stock unless marked wasted" do
      expect { void_late! }.to change { on_hand }.from(7).to(10)
    end

    it "is booked as waste when marked wasted" do
      expect { void_late!(food_wasted: "1") }.not_to change { on_hand }

      waste = StockAdjustment.where(adjustment_type: "waste_spoilage", source: late).sole
      expect(waste.quantity_delta).to eq(-3)
      expect(StockBatch.where(ingredient: ingredient, location: branch).sum(:quantity_remaining)).to eq(7)
    end
  end
end
