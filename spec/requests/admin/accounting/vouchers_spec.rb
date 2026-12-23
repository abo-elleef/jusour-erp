# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Accounting::Vouchers", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:owner)   { create(:user, :owner, company: company) }
  let(:cash) do
    Treasury.create!(name: "Cash", treasury_type: "cash_drawer", balance_cents: 100_000,
                     opening_balance_cents: 100_000, company: company)
  end
  let(:category) do
    ExpenseCategory.create!(name: "Rent", category_type: "rent", position: 1, company: company)
  end

  before { sign_in owner }

  # On account: no treasury, so nothing has been paid and a voucher has
  # something to settle.
  def unpaid_expense!(amount_cents: 30_000, date: Date.new(2026, 9, 1))
    Expense.create!(expense_category: category, user: owner, company: company,
                    description: "September rent", amount_cents: amount_cents,
                    expense_date: date)
  end

  describe "GET /admin/accounting/vouchers/party_search" do
    it "finds a regular customer by name or phone for the party picker" do
      doctor = create(:customer, company: company, name: "Dr. Search", customer_type: "regular",
                                 phone: "01055550000")

      get party_search_admin_accounting_vouchers_path(q: "0105555")

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq([{ "value" => "Customer:#{doctor.id}", "label" => "Dr. Search",
                                            "keywords" => "01055550000" }])
    end

    it "re-renders a form with a picked regular customer's name" do
      doctor = create(:customer, company: company, name: "Dr. Picked", customer_type: "regular")

      get new_admin_accounting_voucher_path(direction: "receipt")
      expect(response.body).not_to include("Dr. Picked")

      post admin_accounting_vouchers_path, params: { voucher: { direction: "receipt",
                                                                party_selection: "Customer:#{doctor.id}" } }
      expect(response.body).to include("Dr. Picked")
    end
  end

  describe "GET /admin/accounting/vouchers/party_balance" do
    def balance_for(party)
      get party_balance_admin_accounting_vouchers_path(party: party)
      response.parsed_body
    end

    it "says a customer who owes us has it against them (عليه)" do
      customer = create(:customer, company: company, name: "Dr. Owes")
      allow_any_instance_of(Customer).to receive(:ar_balance_cents).and_return(150_000)

      expect(balance_for("Customer:#{customer.id}")).to include("side" => "owes_us")
    end

    it "says a supplier we owe has it for them (له)" do
      supplier = Supplier.create!(name: "Fresh Farms", lead_time_days: 2, company: company)
      allow_any_instance_of(Supplier).to receive(:ap_balance_cents).and_return(20_000)

      expect(balance_for("Supplier:#{supplier.id}")).to include("side" => "we_owe")
    end

    it "says an employee the company owes has it for them, and one who owes has it against" do
      allow_any_instance_of(User).to receive(:staff_balance_cents).and_return(5_000)
      expect(balance_for("User:#{owner.id}")).to include("side" => "we_owe")

      allow_any_instance_of(User).to receive(:staff_balance_cents).and_return(-5_000)
      expect(balance_for("User:#{owner.id}")).to include("side" => "owes_us")
    end

    it "is settled at zero and not found for an unknown party" do
      customer = create(:customer, company: company)
      expect(balance_for("Customer:#{customer.id}")).to include("side" => "settled")

      get party_balance_admin_accounting_vouchers_path(party: "Order:1")
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /admin/accounting/vouchers" do
    it "lists vouchers with both directions" do
      cash
      unpaid_expense!
      ::Accounting::RecordVoucherService.new(
        direction: Voucher::PAYMENT, treasury: cash, user: owner, amount_cents: 5_000
      ).call

      get admin_accounting_vouchers_path(start_date: Date.current.beginning_of_year, end_date: Date.current)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("PV-#{Date.current.year}-00001")
    end

    it "renders when there is nothing to show" do
      get admin_accounting_vouchers_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("accounting.vouchers.empty"))
    end

    it "filters by direction" do
      cash
      ::Accounting::RecordVoucherService.new(direction: Voucher::PAYMENT, treasury: cash,
                                             user: owner, amount_cents: 5_000).call
      ::Accounting::RecordVoucherService.new(direction: Voucher::RECEIPT, treasury: cash,
                                             user: owner, amount_cents: 7_000).call

      get admin_accounting_vouchers_path(direction: Voucher::RECEIPT,
                                         start_date: Date.current.beginning_of_year,
                                         end_date: Date.current)

      expect(response.body).to include("RV-#{Date.current.year}-00001")
      expect(response.body).not_to include("PV-#{Date.current.year}-00001")
    end

    describe "search" do
      let(:range) { { start_date: Date.current.beginning_of_year, end_date: Date.current } }
      let(:year)  { Date.current.year }

      def issue(direction: Voucher::PAYMENT, **attrs)
        ::Accounting::RecordVoucherService.new(direction: direction, treasury: cash,
                                               user: owner, amount_cents: 5_000, **attrs).call
      end

      it "finds by counterparty and by notes, and hides the rest" do
        cash
        issue(counterparty: "Al Nour Trading")
        issue(notes: "october delivery")

        get admin_accounting_vouchers_path(range.merge(search: "nour"))
        expect(response.body).to include("PV-#{year}-00001")
        expect(response.body).not_to include("PV-#{year}-00002")

        get admin_accounting_vouchers_path(range.merge(search: "DELIVERY"))
        expect(response.body).to include("PV-#{year}-00002")
        expect(response.body).not_to include("PV-#{year}-00001")
      end

      it "finds by the voucher's own party name" do
        cash
        supplier = Supplier.create!(name: "Delta Packaging", company: company)
        issue(party_type: "Supplier", party_id: supplier.id)
        issue(counterparty: "someone else")

        get admin_accounting_vouchers_path(range.merge(search: "delta"))

        expect(response.body).to include("PV-#{year}-00001")
        expect(response.body).not_to include("PV-#{year}-00002")
      end

      it "finds by voucher number" do
        cash
        issue
        issue

        get admin_accounting_vouchers_path(range.merge(search: "00002"))

        expect(response.body).to include("PV-#{year}-00002")
        expect(response.body).not_to include("PV-#{year}-00001")
      end

      it "finds by amount, without reading a voucher number as one" do
        cash
        issue(amount_cents: 150_050)
        issue(amount_cents: 200)

        get admin_accounting_vouchers_path(range.merge(search: "1,500.50"))
        expect(response.body).to include("PV-#{year}-00001")
        expect(response.body).not_to include("PV-#{year}-00002")

        get admin_accounting_vouchers_path(range.merge(search: "00001"))
        expect(response.body).to include("PV-#{year}-00001")
        expect(response.body).not_to include("PV-#{year}-00002")
      end

      it "treats % and _ literally and keeps the other filters" do
        cash
        issue(counterparty: "plain name")
        issue(direction: Voucher::RECEIPT, counterparty: "plain name")

        get admin_accounting_vouchers_path(range.merge(search: "%"))
        expect(response.body).not_to include("PV-#{year}-00001")

        get admin_accounting_vouchers_path(range.merge(search: "plain", direction: Voucher::RECEIPT))
        expect(response.body).to include("RV-#{year}-00001")
        expect(response.body).not_to include("PV-#{year}-00001")
      end
    end

    # One form: changing a filter must never drop another one.
    it "keeps every filter in the one filter bar, and clears only its own" do
      get admin_accounting_vouchers_path(search: "500", treasury_id: cash.id, direction: Voucher::PAYMENT, page: 1,
                                         start_date: "2026-09-01", end_date: "2026-09-30")

      bars = Nokogiri::HTML(response.body).css("main form[method=get]")
      expect(bars.size).to eq(1)
      values = bars.first.css("input[name]").map { |input| [input["name"], input["value"]] }
      expect(values).to contain_exactly(["search", "500"], ["start_date", "2026-09-01"], ["end_date", "2026-09-30"],
                                        ["treasury_id", cash.id], ["direction", Voucher::PAYMENT])

      clear = bars.first.css("a").find { |link| link.text == I18n.t("actions.clear") }
      expect(Rack::Utils.parse_query(URI(clear["href"]).query))
        .to eq("direction" => Voucher::PAYMENT, "start_date" => "2026-09-01", "end_date" => "2026-09-30")
    end

    it "exports CSV" do
      cash
      ::Accounting::RecordVoucherService.new(direction: Voucher::PAYMENT, treasury: cash,
                                             user: owner, amount_cents: 5_000).call

      get admin_accounting_vouchers_path(format: :csv,
                                         start_date: Date.current.beginning_of_year,
                                         end_date: Date.current)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("PV-#{Date.current.year}-00001")
    end
  end

  describe "GET /admin/accounting/vouchers/new" do
    it "offers the unpaid expenses a payment voucher could settle" do
      cash
      unpaid_expense!

      get new_admin_accounting_voucher_path(direction: Voucher::PAYMENT)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("September rent")
    end

    it "says so when there is nothing outstanding" do
      cash
      get new_admin_accounting_voucher_path(direction: Voucher::PAYMENT)
      expect(response.body).to include(I18n.t("accounting.vouchers.nothing_unpaid"))
    end

    it "does not offer an expense that was already paid on issue" do
      Expense.create!(expense_category: category, user: owner, company: company,
                      treasury: cash, description: "Fuel paid now",
                      amount_cents: 4_000, expense_date: Date.current)

      get new_admin_accounting_voucher_path(direction: Voucher::PAYMENT)

      expect(response.body).not_to include("Fuel paid now")
    end
  end

  describe "POST /admin/accounting/vouchers" do
    it "issues a payment voucher that settles an unpaid expense" do
      expense = unpaid_expense!(amount_cents: 30_000)

      expect {
        post admin_accounting_vouchers_path, params: {
          voucher: { direction: Voucher::PAYMENT, treasury_id: cash.id,
                     voucher_date: "2026-10-05", amount_pounds: "300.00",
                     counterparty: "Landlord", notes: "Sept rent" },
          settles: "Expense:#{expense.id}"
        }
      }.to change(Voucher, :count).by(1)

      voucher = Voucher.sole
      expect(voucher.voucher_date).to eq(Date.new(2026, 10, 5))
      expect(voucher.amount_cents).to eq(30_000)
      expect(voucher.payment_allocations.sole.settles).to eq(expense)
      expect(cash.reload.balance_cents).to eq(70_000)
      expect(expense.reload.outstanding_cents).to eq(0)
      expect(response).to redirect_to(admin_accounting_voucher_path(voucher))
    end

    it "settles only part of an expense when a smaller amount is given" do
      expense = unpaid_expense!(amount_cents: 30_000)

      post admin_accounting_vouchers_path, params: {
        voucher: { direction: Voucher::PAYMENT, treasury_id: cash.id,
                   voucher_date: Date.current.to_s, amount_pounds: "100.00" },
        settles: "Expense:#{expense.id}", allocation_amount_pounds: "100.00"
      }

      expect(expense.reload.outstanding_cents).to eq(20_000)
    end

    it "puts money on a party's account when that is what was picked" do
      post admin_accounting_vouchers_path, params: {
        voucher_for: "account",
        voucher: { direction: Voucher::RECEIPT, treasury_id: cash.id,
                   voucher_date: Date.current.to_s, amount_pounds: "50.00",
                   party_selection: "User:#{owner.id}" }
      }

      voucher = Voucher.sole
      expect(voucher.payment_allocations).to be_empty
      expect(voucher.unallocated_cents).to eq(5_000)
      expect(cash.reload.balance_cents).to eq(105_000)
    end

    it "refuses to settle more than the voucher is worth, and writes nothing" do
      expense = unpaid_expense!(amount_cents: 30_000)

      expect {
        post admin_accounting_vouchers_path, params: {
          voucher: { direction: Voucher::PAYMENT, treasury_id: cash.id,
                     voucher_date: Date.current.to_s, amount_pounds: "50.00" },
          settles: "Expense:#{expense.id}", allocation_amount_pounds: "300.00"
        }
      }.not_to change(Voucher, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(cash.reload.balance_cents).to eq(100_000)
    end
  end

  describe "GET /admin/accounting/vouchers/:id" do
    it "shows the document, what it settled and the entry it wrote" do
      expense = unpaid_expense!
      voucher = ::Accounting::RecordVoucherService.new(
        direction: Voucher::PAYMENT, treasury: cash, user: owner, amount_cents: 30_000,
        counterparty: "Landlord",
        allocations: [{ settles: expense, amount_cents: 30_000 }]
      ).call

      get admin_accounting_voucher_path(voucher)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(voucher.number)
      expect(response.body).to include("Landlord")
      expect(response.body).to include("September rent")
      expect(response.body).to include(JournalEntry.for_source(voucher).sole.entry_number)
    end
  end

  describe "DELETE /admin/accounting/vouchers/:id" do
    it "voids the voucher and gives the money back" do
      expense = unpaid_expense!
      voucher = ::Accounting::RecordVoucherService.new(
        direction: Voucher::PAYMENT, treasury: cash, user: owner, amount_cents: 30_000,
        allocations: [{ settles: expense, amount_cents: 30_000 }]
      ).call
      expect(cash.reload.balance_cents).to eq(70_000)

      # Voided, not destroyed — the document stays in the book.
      expect { delete admin_accounting_voucher_path(voucher) }
        .to change { Voucher.active.count }.by(-1)
        .and change { Voucher.count }.by(0)
      expect(voucher.reload).to be_voided

      expect(cash.reload.balance_cents).to eq(100_000)
      expect(expense.reload.outstanding_cents).to eq(30_000)
      expect(JournalEntry.where(source_record_type: "Voucher", source_record_id: voucher.id)).to be_empty
    end

    it "puts an expense paid on the spot back on account, ready to be paid again" do
      expense = Expense.create!(expense_category: category, user: owner, company: company, treasury: cash,
                                description: "Fuel", amount_cents: 30_000, expense_date: Date.new(2026, 9, 1))
      # A branch made compulsory since must not stop the void.
      category.update!(requires_location: true)

      delete admin_accounting_voucher_path(Voucher.sole)

      expect(cash.reload.balance_cents).to eq(100_000)
      expect(expense.reload).to have_attributes(treasury_id: nil, outstanding_cents: 30_000)
      expect(JournalEntry.for_source(expense).count).to eq(1)
      get new_admin_accounting_voucher_path(direction: "payment")
      expect(response.body).to include("Expense:#{expense.id}")

      # Editing it later must not quietly pay it again.
      Current.company = company
      expense.update!(amount_cents: 31_000, location: create(:location, company: company))
      expect(Voucher.active).to be_empty
      expect(cash.reload.balance_cents).to eq(100_000)
    end

    it "puts an income received on the spot back on account" do
      income = Income.create!(
        income_category: IncomeCategory.create!(name: "Catering", category_type: "catering", position: 1, company: company),
        user: owner, company: company, treasury: cash, description: "Event", amount_cents: 20_000,
        income_date: Date.new(2026, 9, 1)
      )

      delete admin_accounting_voucher_path(Voucher.sole)

      expect(cash.reload.balance_cents).to eq(100_000)
      expect(income.reload).to have_attributes(treasury_id: nil, outstanding_cents: 20_000)
    end

    it "refuses to void a voucher that only documents history" do
      voucher = Voucher.create!(company: company, direction: Voucher::PAYMENT, treasury: cash,
                                user: owner, amount_cents: 5_000, voucher_date: Date.current,
                                backfilled_at: Time.current)

      delete admin_accounting_voucher_path(voucher)

      expect(Voucher.exists?(voucher.id)).to be(true)
    end
  end
end
