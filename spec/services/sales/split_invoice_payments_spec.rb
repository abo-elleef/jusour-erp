# frozen_string_literal: true

require "rails_helper"

# An invoice paid by several methods, each payment approved and booked on its own.
RSpec.describe Sales::InvoicePayments do
  let(:company) { create(:company, business_type: "distribution") }
  let(:user) { create(:user, :owner, company: company) }
  let(:rep) { create(:user, company: company, role: "manager") }
  let(:saif) { create(:user, company: company, role: "manager") }
  let(:nagar) { create(:user, company: company, role: "manager") }
  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:ingredient) { create(:ingredient, company: company, ingredient_category: category, name: "Kit", unit: "kg") }
  let(:customer) { create(:customer, company: company, name: "Clinic") }
  let(:shipping_company) { create(:shipping_company, company: company) }
  let!(:drawer) { treasury("Drawer", "cash_drawer") }
  let(:bank) { treasury("Bank", "bank") }
  let(:wallet) { treasury("Wallet", "bank") }
  let(:instapay) { create(:sales_payment_method, company: company, treasury: bank, name: "InstaPay") }
  let(:vodafone) { create(:sales_payment_method, company: company, treasury: wallet, name: "Vodafone") }
  let(:confirm_error) { Sales::ConfirmCustomerInvoiceService::Error }

  around { |example| I18n.with_locale(:en) { example.run } }

  before do
    Current.company = company
    StockBatch.create!(ingredient: ingredient, location: location, quantity_received: 100,
      quantity_remaining: 100, cost_per_unit_cents: 1_000, received_on: Date.current)
    IngredientLocation.create!(ingredient: ingredient, location: location, quantity_on_hand: 100)
    rep.update!(assigned_treasury: drawer)
    instapay.approvers << saif
    vodafone.approvers << nagar
  end

  def treasury(name, type)
    Treasury.create!(name: name, treasury_type: type, balance_cents: 0, opening_balance_cents: 0, company: company)
  end

  # Total 120,000. payments: [[choice, cents], …]
  def invoice(*payments, **attrs)
    inv = CustomerInvoice.new({ company: company, customer: customer, user: rep, location: location,
      invoice_date: Date.current, payment_method: "split" }.merge(attrs))
    inv.customer_invoice_lines.build(ingredient: ingredient, quantity: 6, unit: "kg", unit_price_cents: 20_000)
    payments.each { |choice, cents| inv.invoice_payments.build(method_choice: choice.try(:id) || choice, amount_cents: cents) }
    inv.save!
    inv
  end

  def confirm(inv, by: rep) = Sales::ConfirmCustomerInvoiceService.new(inv, by).call
  def approve(inv, method, by:) = described_class.new(inv, by).approve!(payment(inv, method).id)
  def reject(inv, method, by:) = described_class.new(inv, by).reject!(payment(inv, method).id)
  def payment(inv, method) = inv.reload.invoice_payments.find { |p| p.sales_payment_method_id == method.id }
  def ar = customer.reload.ar_balance_cents
  def stock = ingredient.stock_batches.sum(:quantity_remaining).to_d
  def balances = [drawer, bank, wallet].map { |t| t.reload.balance_cents }

  # Every treasury's cached balance equals what the journal says.
  def expect_books_to_agree
    [drawer, bank, wallet, customer.reload.ar_treasury].compact.each do |t|
      lines = JournalEntryLine.where(account_code: t.reload.to_account.code)
      expect(lines.sum(:debit_cents) - lines.sum(:credit_cents)).to eq(t.balance_cents), t.name
    end
  end

  def revenue_cents
    lines = JournalEntryLine.where(account_code: Accounting::SystemAccount::SALES_REVENUE.code)
    lines.sum(:credit_cents) - lines.sum(:debit_cents)
  end

  it "confirms only when every payment is approved, booking each as it comes in" do
    inv = invoice([instapay, 70_000], [vodafone, 40_000], ["cash", 10_000])
    expect(confirm(inv).pending_confirmation).to be(true)

    # Cash is in the drawer already, and held: the customer can't spend it elsewhere.
    expect(balances).to eq([10_000, 0, 0])
    expect([inv.reload.status, stock, ar, customer.available_credit_cents]).to eq(["pending_payment_confirmation", 100, -10_000, 0])

    expect(approve(inv, instapay, by: saif)).to be_nil
    expect([inv.reload.status, stock, balances]).to eq(["pending_payment_confirmation", 100, [10_000, 70_000, 0]])
    expect(customer.reload.available_credit_cents).to eq(0)
    expect(revenue_cents).to eq(0)

    approve(inv, vodafone, by: nagar)
    expect(inv.reload).to have_attributes(status: "confirmed", payment_status: "paid", amount_paid_cents: 120_000)
    expect([stock, ar, balances]).to eq([94, 0, [10_000, 70_000, 40_000]])
    expect(revenue_cents).to eq(120_000)
    expect(customer.total_spent_cents).to eq(120_000)
    expect(payment(inv, instapay)).to have_attributes(received_by: saif, voucher: have_attributes(amount_cents: 70_000, treasury: bank))
    expect_books_to_agree
  end

  it "starts a delivery's shipping only after the last approval" do
    inv = invoice([instapay, 70_000], [vodafone, 50_000], fulfillment_method: "delivery", shipping_company: shipping_company)
    confirm(inv)
    approve(inv, vodafone, by: nagar)
    expect(inv.reload.shipping_status).to be_nil
    expect { Sales::DispatchCustomerInvoiceService.new(inv, user).call }.to raise_error(Sales::DispatchCustomerInvoiceService::Error)

    approve(inv, instapay, by: saif)
    expect(inv.reload.shipping_status).to eq("waiting_for_shipping")
  end

  it "confirms at once when nothing needs approval" do
    instapay.update!(requires_approval: false)
    inv = invoice([instapay, 70_000], ["cash", 50_000])
    confirm(inv)
    expect([inv.reload.status, stock, ar]).to eq(["confirmed", 94, 0])
  end

  it "tells each approver only about their own payment, and lets them approve only that" do
    inv = invoice([instapay, 70_000], [vodafone, 50_000])
    confirm(inv)

    told = Notification.where(recipient: [saif, nagar]).to_h { |n| [n.recipient, n.params.dig("message_params", "collect_cents")] }
    expect(told).to eq(saif => 70_000, nagar => 50_000)
    expect(Sales::PaymentApproval.can_approve?(saif, inv.reload)).to be(true)
    expect(Sales::PaymentApproval.can_approve_method?(saif, vodafone)).to be(false)
    approve(inv, instapay, by: saif)
    expect(Sales::PaymentApproval.can_approve?(saif, inv.reload)).to be(false)
    expect(Sales::PaymentApproval.can_approve?(nagar, inv)).to be(true)
  end

  it "never confirms by confirming again while a payment waits" do
    inv = invoice([instapay, 70_000], ["cash", 50_000])
    confirm(inv)
    expect { confirm(inv, by: user) }.to raise_error(confirm_error, /waiting/)
    expect([inv.reload.status, stock]).to eq(["pending_payment_confirmation", 100])
  end

  it "does not receive the same payment twice" do
    inv = invoice([instapay, 70_000], [vodafone, 50_000])
    confirm(inv)
    id = payment(inv, instapay).id
    described_class.new(CustomerInvoice.find(inv.id), saif).approve!(id)
    expect { described_class.new(inv, saif).approve!(id) }.to raise_error(described_class::Error)
    expect(bank.reload.balance_cents).to eq(70_000)
  end

  describe "a rejected payment" do
    it "goes back to draft keeping the received ones, and only the rest is sent again" do
      inv = invoice([instapay, 70_000], [vodafone, 50_000])
      confirm(inv)
      approve(inv, instapay, by: saif)
      reject(inv, vodafone, by: nagar)

      expect(inv.reload.status).to eq("draft")
      expect(inv.invoice_payments.map(&:status)).to contain_exactly("received", "rejected")
      expect(customer.reload.available_credit_cents).to eq(0)

      # The sale grew, too: one more line, the rest in cash.
      inv.customer_invoice_lines.build(ingredient: ingredient, quantity: 1, unit: "kg", unit_price_cents: 20_000)
      inv.update!(invoice_payments_attributes: [{ "id" => payment(CustomerInvoice.find(inv.id), vodafone).id, "method_choice" => "cash", "amount_pounds" => "700" }])
      confirm(inv)

      expect(inv.reload).to have_attributes(status: "confirmed", total_cents: 140_000, amount_paid_cents: 140_000)
      expect([ar, balances]).to eq([0, [70_000, 70_000, 0]])
      expect_books_to_agree
    end

    it "locks the received payment, the customer and the payment type" do
      inv = invoice([instapay, 70_000], [vodafone, 50_000])
      confirm(inv)
      approve(inv, instapay, by: saif)
      described_class.new(inv, rep).withdraw!

      received = payment(inv, instapay)
      inv.update!(invoice_payments_attributes: [{ "id" => received.id, "amount_pounds" => "1", "_destroy" => "1" }])
      expect(received.reload.amount_cents).to eq(70_000)
      expect(received.update(amount_cents: 1)).to be(false)
      expect(CustomerInvoice.find(inv.id).update(payment_method: "cash")).to be(false)
      expect(CustomerInvoice.find(inv.id).update(customer: create(:customer, company: company, name: "Other"))).to be(false)
      expect(CustomerInvoicePayment.where(customer_invoice_id: inv.id).count).to eq(2)
    end
  end

  it "keeps no single method of its own, and its payments keep their methods from being deleted" do
    inv = invoice([vodafone, 70_000], ["cash", 50_000], sales_payment_method: instapay)
    expect(inv.sales_payment_method_id).to be_nil
    expect([instapay.deletable?, vodafone.deletable?]).to eq([true, false])
  end

  it "refuses payments that don't add up, and changes nothing" do
    inv = invoice([instapay, 70_000], ["cash", 40_000])
    expect { confirm(inv) }.to raise_error(confirm_error, /1,100\.00.*1,200\.00/)
    expect([inv.reload.status, balances, inv.invoice_payments.map(&:status).uniq]).to eq(["draft", [0, 0, 0], ["draft"]])
  end

  it "needs each payment's own proof image" do
    vodafone.update!(requires_proof_image: true)
    inv = invoice([instapay, 70_000], [vodafone, 50_000])
    expect { confirm(inv) }.to raise_error(confirm_error, /Vodafone/)
  end

  it "drops the payments when another method is chosen on the draft" do
    inv = invoice([instapay, 70_000], ["cash", 50_000])
    CustomerInvoice.find(inv.id).update!(payment_method: "cash")
    expect(CustomerInvoicePayment.where(customer_invoice_id: inv.id)).to be_empty
  end

  describe "the rest as cash on delivery" do
    it "ships after the approvals and charges the courier only its part" do
      inv = invoice([instapay, 70_000], ["cash_on_delivery", 50_000], fulfillment_method: "delivery", shipping_company: shipping_company)
      confirm(inv)
      approve(inv, instapay, by: saif)
      expect(inv.reload).to have_attributes(status: "confirmed", payment_status: "partially_paid", amount_paid_cents: 70_000, shipping_status: "waiting_for_shipping")
      expect(revenue_cents).to eq(70_000)

      Sales::DispatchCustomerInvoiceService.new(inv, user).call
      expect(inv.reload).to have_attributes(payment_status: "paid", amount_paid_cents: 120_000)
      expect([shipping_company.reload.balance_cents, revenue_cents, ar]).to eq([50_000, 120_000, 0])
    end

    it "is refused on a pickup" do
      inv = invoice([instapay, 70_000], ["cash_on_delivery", 50_000])
      expect { confirm(inv) }.to raise_error(confirm_error, /delivery/i)
    end
  end

  describe "with the customer's older balance" do
    it "uses older credit first and the payments for the rest" do
      Accounting::CustomerArLedgerService.new(customer).credit!(amount_cents: 20_000, user: user, occurred_on: Date.current)
      inv = invoice([instapay, 60_000], ["cash", 40_000], use_customer_credit: true)
      confirm(inv)
      expect(customer.reload.available_credit_cents).to eq(0)
      approve(inv, instapay, by: saif)
      expect(inv.reload).to have_attributes(status: "confirmed", customer_credit_cents: 20_000, amount_paid_cents: 120_000)
      expect(ar).to eq(0)
    end

    it "leaves an older debt as it was" do
      Accounting::CustomerArLedgerService.new(customer).charge!(amount_cents: 30_000, user: user, occurred_on: Date.current)
      inv = invoice([instapay, 70_000], ["cash", 50_000])
      confirm(inv)
      approve(inv, instapay, by: saif)
      expect([inv.reload.payment_status, ar]).to eq(["paid", 30_000])
    end

    it "counts held payments against the limit of an on-account sale" do
      customer.update!(credit_hard_limit_cents: 100_000)
      confirm(invoice([instapay, 70_000], ["cash", 50_000]))
      on_account = invoice(payment_method: "on_account")
      expect { confirm(on_account) }.to raise_error(Sales::ConfirmCustomerInvoiceService::CreditBlocked)
    end
  end

  describe "undoing" do
    it "keeps the money as the customer's credit when cancelled, and frees its vouchers" do
      inv = invoice([instapay, 70_000], ["cash", 50_000])
      confirm(inv)
      approve(inv, instapay, by: saif)
      voucher = payment(inv, instapay).voucher
      expect(VoucherPolicy.new(user, voucher).destroy?).to be(false)

      Sales::CancelCustomerInvoiceService.new(inv, user, reason: "mistake").call
      expect([ar, customer.available_credit_cents, stock, revenue_cents]).to eq([-120_000, 120_000, 100, 0])
      expect([balances, customer.total_spent_cents]).to eq([[50_000, 70_000, 0], 0])
      expect(VoucherPolicy.new(user, voucher).destroy?).to be(true)
      expect_books_to_agree
    end

    it "frees received payments as credit when voided before approval" do
      inv = invoice([instapay, 70_000], ["cash", 50_000])
      confirm(inv)
      inv.update!(status: "void")
      expect(customer.reload.available_credit_cents).to eq(50_000)
    end
  end

  describe "figures" do
    it "counts the cash part in the drawer of whoever took it, before the rest is approved" do
      confirm(invoice([instapay, 70_000], ["cash", 50_000]))
      summary = Accounting::SessionSalesSummary.for_user_window(user_id: rep.id, start_time: 1.hour.ago, end_time: 1.hour.from_now)
      expect(summary.cash_cents).to eq(50_000)
    end

    it "splits the sales report by each payment's method" do
      inv = invoice([instapay, 70_000], ["cash", 50_000])
      confirm(inv)
      approve(inv, instapay, by: saif)
      service = Sales::SalesReportService.new(Date.current, Date.current)
      expect(service.by_payment_method.to_h { |r| [r.key, [r.units, r.revenue_cents]] })
        .to eq("online" => [1, 70_000], "cash" => [1, 50_000])
      expect(service.payment_method_variety).to eq(2)
    end
  end
end
