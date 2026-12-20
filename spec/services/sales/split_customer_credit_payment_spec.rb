# frozen_string_literal: true

require "rails_helper"

# An invoice paid partly from the customer's credit, the rest by its method.
RSpec.describe "Customer invoice paid by credit plus another method" do
  let(:company) { create(:company, business_type: "distribution") }
  let(:user) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:ingredient) { create(:ingredient, company: company, ingredient_category: category, name: "Kit", unit: "kg") }
  let(:customer) { create(:customer, company: company, name: "Clinic") }
  let(:shipping_company) { create(:shipping_company, company: company) }
  let!(:drawer) { Sales::SettlementTreasury.cash_treasury(user, company) || treasury("Drawer", "cash_drawer") }
  let(:bank) { treasury("Bank", "bank") }
  let(:instapay) { create(:sales_payment_method, company: company, treasury: bank, name: "InstaPay") }

  around { |example| I18n.with_locale(:en) { example.run } }

  before do
    Current.company = company
    StockBatch.create!(ingredient: ingredient, location: location, quantity_received: 100,
      quantity_remaining: 100, cost_per_unit_cents: 1_000, received_on: Date.current)
    IngredientLocation.create!(ingredient: ingredient, location: location, quantity_on_hand: 100)
  end

  def treasury(name, type)
    Treasury.create!(name: name, treasury_type: type, balance_cents: 0, opening_balance_cents: 0, company: company)
  end

  def give_credit(cents)
    Accounting::CustomerArLedgerService.new(customer.reload).credit!(amount_cents: cents, user: user, occurred_on: Date.current)
  end

  # Total 120,000.
  def invoice(method, **attrs)
    inv = CustomerInvoice.new({ company: company, customer: customer, user: user, location: location,
      invoice_date: Date.current, payment_method: method, use_customer_credit: true }.merge(attrs))
    inv.customer_invoice_lines.build(ingredient: ingredient, quantity: 6, unit: ingredient.unit, unit_price_cents: 20_000)
    inv.save!
    inv
  end

  def confirm(inv) = Sales::ConfirmCustomerInvoiceService.new(CustomerInvoice.find(inv.id), user).call
  def ar = customer.reload.ar_balance_cents
  def stock = ingredient.stock_batches.sum(:quantity_remaining).to_d

  def revenue_cents(inv)
    JournalEntry.for_source(inv).flat_map { |e| e.lines.to_a }
                .select { |l| l.account_code == Accounting::SystemAccount::SALES_REVENUE.code }
                .sum { |l| l.credit_cents - l.debit_cents }
  end

  error = Sales::ConfirmCustomerInvoiceService::Error

  describe "cash" do
    it "takes the credit first and only the rest into the drawer" do
      give_credit(50_000)
      inv = invoice("cash")
      confirm(inv)

      expect(inv.reload).to have_attributes(status: "confirmed", payment_status: "paid", payment_method: "cash",
        customer_credit_cents: 50_000, collect_cents: 70_000, amount_paid_cents: 120_000, treasury_id: drawer.id)
      expect(ar).to eq(0)
      expect(drawer.reload.balance_cents).to eq(70_000)
      expect(customer.total_spent_cents).to eq(120_000)
      expect(stock).to eq(94)
      expect(JournalEntry.for_source(inv).count).to eq(2)
      expect(revenue_cents(inv)).to eq(120_000)
    end

    it "puts both parts back when cancelled" do
      give_credit(50_000)
      inv = invoice("cash")
      confirm(inv)

      Sales::CancelCustomerInvoiceService.new(inv.reload, user, reason: "mistake").call

      expect(ar).to eq(-50_000)
      expect(customer.available_credit_cents).to eq(50_000)
      expect(customer.total_spent_cents).to eq(0)
      expect(drawer.reload.balance_cents).to eq(0)
      expect(stock).to eq(100)
      expect(JournalEntry.for_source(inv)).to be_empty
    end

    it "counts only the cash part in the drawer's expected cash" do
      give_credit(50_000)
      confirm(invoice("cash"))

      summary = Accounting::SessionSalesSummary.for_user_window(user_id: user.id, start_time: 1.hour.ago, end_time: 1.hour.from_now)
      expect(summary.cash_cents).to eq(70_000)
    end

    it "is a plain customer-credit invoice when the credit covers it all" do
      give_credit(120_000)
      inv = invoice("cash")
      confirm(inv)

      expect(inv.reload).to have_attributes(payment_method: "customer_credit", payment_status: "paid", treasury_id: nil,
        use_customer_credit: false, customer_credit_cents: 0)
      expect(drawer.reload.balance_cents).to eq(0)
      expect(ar).to eq(0)
    end

    it "refuses when the customer has no credit, and changes nothing" do
      inv = invoice("cash")

      expect { confirm(inv) }.to raise_error(error, /no credit/)
      expect(inv.reload.status).to eq("draft")
      expect(stock).to eq(100)
    end
  end

  describe "online payment that needs approval" do
    it "waits for approval holding the credit, then settles both parts" do
      create(:user, company: company, role: "manager")
      give_credit(50_000)
      inv = invoice("online", sales_payment_method: instapay)

      expect { confirm(inv) }.to change(Notification, :count)
      expect(inv.reload).to have_attributes(status: "pending_payment_confirmation", customer_credit_cents: 50_000)
      expect(Notification.last.params.dig("message_params", "collect_cents")).to eq(70_000)
      expect([ar, bank.reload.balance_cents, stock]).to eq([-50_000, 0, 100])
      expect(customer.available_credit_cents).to eq(0)

      confirm(inv)
      expect(inv.reload).to have_attributes(status: "confirmed", payment_status: "paid", amount_paid_cents: 120_000, treasury_id: bank.id)
      expect([ar, bank.reload.balance_cents, stock]).to eq([0, 70_000, 94])
      expect(revenue_cents(inv)).to eq(120_000)
    end

    it "keeps the held credit away from another invoice until rejected" do
      give_credit(50_000)
      pending = invoice("online", sales_payment_method: instapay)
      confirm(pending)
      other = invoice("cash")

      expect { confirm(other) }.to raise_error(error, /no credit/)

      pending.reload.update!(status: "draft")
      expect(pending.customer_credit_cents).to eq(0)
      confirm(other)
      expect(other.reload.customer_credit_cents).to eq(50_000)
    end

    it "refuses approval when the credit was spent some other way" do
      give_credit(50_000)
      inv = invoice("online", sales_payment_method: instapay)
      confirm(inv)
      Accounting::CustomerArLedgerService.new(customer.reload).charge!(amount_cents: 20_000, user: user, occurred_on: Date.current)

      expect { confirm(inv) }.to raise_error(error, /300\.00.*500\.00/)
      expect(inv.reload.status).to eq("pending_payment_confirmation")
      expect(bank.reload.balance_cents).to eq(0)
    end

    it "is approved after an on-account sale, which stays owed" do
      give_credit(50_000)
      inv = invoice("online", sales_payment_method: instapay)
      confirm(inv)
      owed = invoice("on_account")
      confirm(owed)
      expect(ar).to eq(70_000)

      confirm(inv)
      expect(inv.reload).to have_attributes(status: "confirmed", payment_status: "paid", customer_credit_cents: 50_000)
      expect(owed.reload.balance_due_cents).to eq(120_000)
      expect([ar, bank.reload.balance_cents]).to eq([120_000, 70_000])
    end

    it "is approved once the later on-account sale has been paid" do
      give_credit(50_000)
      inv = invoice("online", sales_payment_method: instapay)
      confirm(inv)
      owed = invoice("on_account")
      confirm(owed)
      Accounting::RecordVoucherService.new(direction: "receipt", treasury: bank, user: user, amount_cents: 120_000,
        company: company, allocations: [{ settles: owed.reload, amount_cents: 120_000 }]).call

      confirm(inv)
      expect([inv.reload.status, ar]).to eq(["confirmed", 0])
    end

    it "keeps two held credits apart after an on-account sale" do
      give_credit(50_000)
      first = invoice("online", sales_payment_method: instapay)
      confirm(first)
      give_credit(30_000)
      second = invoice("online", sales_payment_method: instapay)
      confirm(second)
      confirm(invoice("on_account"))

      [first, second].each { |inv| confirm(inv) }
      expect([first, second].map { |inv| inv.reload.customer_credit_cents }).to eq([50_000, 30_000])
      expect(ar).to eq(120_000)
    end

    it "still refuses approval when the credit was paid back, even with an older debt or a newer sale" do
      confirm(invoice("on_account"))
      give_credit(170_000)
      inv = invoice("online", sales_payment_method: instapay)
      confirm(inv)
      confirm(invoice("on_account"))
      Accounting::RecordVoucherService.new(direction: "payment", treasury: bank, user: user, amount_cents: 50_000,
        company: company, party_type: "Customer", party_id: customer.id).call

      expect { confirm(inv) }.to raise_error(error, /0\.00.*500\.00/)
      expect(inv.reload.status).to eq("pending_payment_confirmation")
    end

    it "counts the held credit against the limit of an on-account sale" do
      customer.update!(credit_hard_limit_cents: 100_000)
      give_credit(50_000)
      confirm(invoice("online", sales_payment_method: instapay))

      expect { confirm(invoice("on_account")) }.to raise_error(Sales::ConfirmCustomerInvoiceService::CreditBlocked)
    end

    it "needs the proof image only when there is a rest to pay" do
      instapay.update!(requires_proof_image: true)
      give_credit(50_000)
      inv = invoice("online", sales_payment_method: instapay)
      expect { confirm(inv) }.to raise_error(error, /proof/)

      give_credit(70_000)
      expect { confirm(inv) }.not_to change(Notification, :count)
      expect(inv.reload).to have_attributes(status: "confirmed", payment_method: "customer_credit", sales_payment_method_id: nil)
    end
  end

  describe "cash on delivery" do
    let(:cod) { invoice("cash_on_delivery", fulfillment_method: "delivery", shipping_company: shipping_company) }

    it "spends the credit on confirm and charges the courier only the rest" do
      give_credit(50_000)
      confirm(cod)
      expect(cod.reload).to have_attributes(payment_status: "partially_paid", amount_paid_cents: 50_000, balance_due_cents: 70_000)
      expect(ar).to eq(0)

      Sales::DispatchCustomerInvoiceService.new(cod, user).call
      expect(cod.reload).to have_attributes(payment_status: "paid", amount_paid_cents: 120_000)
      expect(shipping_company.reload.balance_cents).to eq(70_000)
      expect(revenue_cents(cod)).to eq(120_000)
    end

    it "gives the credit back when cancelled before dispatch" do
      give_credit(50_000)
      confirm(cod)
      Sales::CancelCustomerInvoiceService.new(cod.reload, user, reason: "mistake").call

      expect([ar, stock]).to eq([-50_000, 100])
      expect(JournalEntry.for_source(cod)).to be_empty
    end
  end

  it "ignores the choice on account" do
    expect(invoice("on_account").use_customer_credit).to be(false)
  end

  it "splits the sales report by payment method and still adds up to the sale" do
    give_credit(50_000)
    confirm(invoice("cash"))

    service = Sales::SalesReportService.new(Date.current, Date.current)
    rows = service.by_payment_method.to_h { |r| [r.name, [r.units, r.revenue_cents]] }
    expect(rows).to eq("cash" => [1, 70_000], "customer_credit" => [1, 50_000])
    expect(service.payment_method_variety).to eq(2)
  end
end
