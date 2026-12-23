# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Unpaid expenses and incomes", type: :request do
  include Devise::Test::IntegrationHelpers

  let!(:company) { Current.company }
  let(:owner)   { create(:user, :owner, company: company) }
  let(:today)   { Date.current }

  let!(:safe) { treasury("Safe") }
  let!(:bank) { treasury("Bank", type: "bank") }
  let!(:rent) { ExpenseCategory.create!(name: "Rent", category_type: "rent", position: 1, company: company) }
  let!(:catering) { IncomeCategory.create!(name: "Catering", category_type: "catering", position: 1, company: company) }

  before { sign_in owner }

  def treasury(name, type: "safe")
    Treasury.create!(name: name, treasury_type: type, balance_cents: 1_000_000,
                     opening_balance_cents: 1_000_000, company: company)
  end

  def expense(description, cents: 10_000, date: today, from: nil, **attrs)
    Expense.create!(expense_category: rent, amount_cents: cents, expense_date: date, description: description,
                    user: owner, treasury: from, company: company, **attrs)
  end

  def income(description, cents: 10_000, date: today, into: nil)
    Income.create!(income_category: catering, amount_cents: cents, income_date: date, description: description,
                   user: owner, treasury: into, company: company)
  end

  def pay(record, cents, from: safe, on: today)
    Accounting::RecordVoucherService.new(
      direction: record.is_a?(Expense) ? "payment" : "receipt", treasury: from, user: owner, amount_cents: cents,
      voucher_date: on, allocations: [{ settles: record, amount_cents: cents }]
    ).call
  end

  # As left behind by voids before voiding cleared the treasury.
  def strand(record)
    Voucher.find(record.payment_allocations.sole.payment_id).void!(reason: :voided_by_user)
    record.reload
  end

  def page = Nokogiri::HTML(response.body)
  def row(text) = page.css("tbody tr").find { |tr| tr.text.include?(text) }
  def money(cents) = ApplicationController.helpers.format_amount(cents)
  def label(side, status) = I18n.t("accounting.#{side}.payment_status.#{status}")

  # The request clears Current when it ends.
  def submit_voucher(record, pounds:, from: safe, direction: "payment", **extra)
    post admin_accounting_vouchers_path, params: {
      voucher_for: "document", settles: "#{record.class.name}:#{record.id}",
      voucher: { direction: direction, treasury_id: from.id, voucher_date: today, amount_pounds: pounds }, **extra
    }
    Current.company = company
  end

  it "computes the same remaining amount as the records themselves" do
    records = [expense("open"), expense("paid", from: safe), expense("part"), strand(expense("stranded", from: safe)),
               income("open in"), income("paid in", into: safe)]
    pay(records[2], 4_000)

    records.each do |record|
      movement = "#{record.class.name}Movement".constantize.find_by!(id: record.id)
      expect(movement.outstanding_cents).to eq(record.reload.outstanding_cents), record.description
    end
  end

  it "treats system records, old supplier payments and category vouchers as having nothing to pay" do
    auto = expense("cogs", is_auto_generated: true)
    old = expense("old supplier", from: safe, source_record_type: "VendorInvoicePayment", source_record_id: SecureRandom.uuid)
    voucher = Accounting::RecordVoucherService.new(direction: "payment", treasury: safe, user: owner, amount_cents: 500,
                                                   category: rent, notes: "direct").call

    statuses = [auto, old, voucher].map { |r| ExpenseMovement.find_by!(id: r.id).payment_status }
    expect(statuses).to eq([nil, :paid, :paid])
    expect(ExpenseMovement.unpaid).to be_empty
  end

  it "shows each expense's status, and a Pay link only where something is left" do
    expense("open one")
    expense("paid one", from: safe)
    pay(expense("part one"), 4_000)

    get admin_accounting_expenses_path
    expect(row("open one").text).to include(label("expenses", "unpaid"))
    expect(row("paid one").text).to include(label("expenses", "paid"))
    expect(row("part one").text).to include(label("expenses", "partly_paid"), money(6_000))
    expect(row("open one").at("[data-testid=settle]")).to be_present
    expect(row("part one").at("[data-testid=settle]")).to be_present
    expect(row("paid one").at("[data-testid=settle]")).to be_nil
  end

  it "lists on the unpaid tab everything open up to the end date, oldest first, with the total left" do
    expense("recent")
    pay(expense("two months old", date: today - 60), 2_500)
    expense("settled", from: safe)
    expense("after the end date", date: today + 5)

    get admin_accounting_expenses_path(status: "unpaid", start_date: today, end_date: today)
    expect(page.css("tr[data-href]").map { |tr| tr.text[/recent|two months old|settled|after the end/] })
      .to eq(["two months old", "recent"])
    expect(page.at("[data-testid=outstanding-total]").text).to eq(money(17_500))
    expect(page.at("[data-testid=unpaid-tab]").text).to include("2")
    expect(page.at("input[name=start_date]")).to be_nil
  end

  it "does the same for incomes, on the page and in the file" do
    income("old uncollected", date: today - 60)
    income("collected", into: safe)

    get admin_accounting_incomes_path(status: "unpaid")
    expect(row("old uncollected").text).to include(label("incomes", "unpaid"))
    expect(row("collected ")).to be_nil

    get admin_accounting_incomes_path(status: "unpaid", format: :csv)
    csv = CSV.parse(response.body, headers: true)
    expect(csv.size).to eq(1)
    expect(csv.first[I18n.t("accounting.shared.status")]).to eq(label("incomes", "unpaid"))
    expect(csv.first[I18n.t("accounting.shared.outstanding")]).to eq(ApplicationController.helpers.plain_money(10_000))
  end

  it "sorts by amount" do
    expense("small", cents: 100)
    expense("large", cents: 90_000)
    expense("middle", cents: 5_000)

    get admin_accounting_expenses_path(sort: "amount", dir: "asc")
    expect(page.css("tbody tr").map { |tr| tr.text[/small|large|middle/] }).to eq(%w[small middle large])
  end

  it "opens the voucher form filled in with what is left" do
    record = expense("rent part")
    pay(record, 4_000)

    get admin_accounting_expenses_path
    get row("rent part").at("[data-testid=settle]")["href"]
    expect(page.at("#settles option[selected]")["value"]).to eq("Expense:#{record.id}")
    expect(page.at("[name='voucher[amount_pounds]']")["value"].to_d).to eq(60)
  end

  it "refuses to pay more than is left, or to pay an income" do
    record = expense("once")
    submit_voucher(record, pounds: "100")
    expect(record.reload.outstanding_cents).to eq(0)

    expect { submit_voucher(record, pounds: "100") }.not_to change(Voucher, :count)
    expect(response).to have_http_status(:unprocessable_entity)
    expect { submit_voucher(income("in"), pounds: "100", direction: "payment") }.not_to change(Voucher, :count)
  end

  describe "a record whose voucher was voided but still names the treasury" do
    let(:record) { strand(expense("stranded", from: safe)) }

    it "is unpaid, and can be paid from another treasury exactly once" do
      expect(ExpenseMovement.find_by!(id: record.id).payment_status).to eq(:unpaid)

      submit_voucher(record, pounds: "100", from: bank, confirm_voided: record.id)
      expect(record.reload).to have_attributes(treasury_id: nil, outstanding_cents: 0)
      expect(Voucher.active.sole.treasury).to eq(bank)
      expect(safe.reload.balance_cents).to eq(1_000_000)
      expect(bank.reload.balance_cents).to eq(990_000)
    end

    it "keeps that payment when the record is edited later" do
      submit_voucher(record, pounds: "100", from: bank, confirm_voided: record.id)
      record.reload.update!(amount_cents: 15_000)

      expect(Voucher.active.count).to eq(1)
      expect(record.reload.outstanding_cents).to eq(5_000)
      expect(safe.reload.balance_cents).to eq(1_000_000)
    end

    it "shows no treasury, says why, and asks before it is paid again" do
      record
      other = expense("other")
      get admin_accounting_expenses_path
      expect(row("stranded").text).to include(I18n.t("accounting.shared.voucher_voided"))
      expect(row("stranded").text).not_to include(safe.name)

      get row("stranded").at("[data-testid=settle]")["href"]
      expect(page.at("[data-testid=voided-warning]")).to be_present

      expect { submit_voucher(record, pounds: "100") }.not_to change(Voucher, :count)
      expect { submit_voucher(record, pounds: "100", confirm_voided: other.id) }.not_to change(Voucher, :count)
      expect(page.at("[data-testid=voided-warning]")).to be_present
      expect(response.body).to include(I18n.t("accounting.vouchers.voided_record.unconfirmed"))
      expect(record.reload.treasury).to eq(safe)
    end
  end

  describe "a record whose voucher was voided by hand" do
    let(:record) { expense("voided now", from: safe) }

    before { Voucher.find(record.payment_allocations.sole.payment_id).void_by_hand!(user: owner) }

    it "is flagged until something pays it" do
      expect(record.reload).to be_voided_voucher
      pay(record, 4_000)
      expect(record.reload).not_to be_voided_voucher
    end

    it "is not confused with a record that was simply never paid" do
      expect(expense("never paid")).not_to be_voided_voucher
    end
  end

  describe "closing a past month" do
    let(:month_end) { today.prev_month.end_of_month }
    let!(:paid_after) { expense("paid after", date: month_end).tap { |r| pay(r, 10_000) } }
    let!(:part_after) { expense("part after", date: month_end).tap { |r| pay(r, 3_000, on: month_end); pay(r, 2_000) } }

    it "shows what was owed on that day, whatever was paid since" do
      get admin_accounting_expenses_path(status: "unpaid", start_date: month_end.beginning_of_month, end_date: month_end)

      expect(page.at("[data-testid=outstanding-total]").text).to eq(money(17_000))
      expect(row("paid after").text).to include(I18n.t("accounting.expenses.paid_later", amount: money(10_000)))
      expect(row("paid after").at("[data-testid=settle]")).to be_nil
      expect(row("part after").at("[data-testid=settle]")).to be_present

      get page.at("[data-testid=match-tab]")["href"]
      expect(page.at("[data-testid=ledger-balance]").text).to eq(money(17_000))
    end

    it "shows only what is left once the end date reaches the payment" do
      get admin_accounting_expenses_path(status: "unpaid", start_date: today, end_date: today)
      expect(page.at("[data-testid=outstanding-total]").text).to eq(money(5_000))
    end
  end

  describe "matching the ledger" do
    def match(movements = ExpenseMovement, as_of: today)
      Accounting::UnpaidReconciliationService.new(movements, as_of: as_of)
    end

    def amounts(match) = match.lines.to_h { |line| [line.key, line.cents] }

    it "agrees with nothing to explain when every record sits on the shared account" do
      expense("open")
      expense("paid", from: safe)
      pay(income("part in"), 4_000)

      expect(match).to have_attributes(list_cents: 10_000, ledger_cents: 10_000, lines: [])
      expect(match(IncomeMovement)).to have_attributes(list_cents: 6_000, ledger_cents: 6_000, lines: [])
    end

    it "names each reason they differ, and leaves nothing unexplained" do
      supplier = Supplier.create!(name: "Nile Transport", company: company)
      expense("open")
      owed = expense("on the supplier", cents: 7_000, party: supplier)
      loose = Accounting::RecordVoucherService.new(direction: "payment", treasury: safe, user: owner, amount_cents: 500).call
      pay(expense("next week", cents: 900, date: today + 7), 900)
      old = expense("old one", cents: 1_500, from: safe)
      Voucher.find(old.payment_allocations.sole.payment_id).tap do |voucher|
        Accounting::JournalEntryService.destroy_for_source!(voucher)
        voucher.update_columns(backfilled_at: Time.current)
      end

      result = match
      expect(amounts(result)).to eq(party_accounts: -7_000, on_account: -500, paid_early: -900, old_payments: 1_500)
      expect(result.list_cents + result.lines.sum(&:cents)).to eq(result.ledger_cents)
      expect(result.lines.first.sources).to eq([owed])
      expect(result.lines.second.sources).to eq([loose])

      get admin_accounting_expenses_path(status: "unpaid")
      expect(row("on the supplier").text).to include(supplier.name)

      get page.at("[data-testid=match-tab]")["href"]
      expect(page.at("[data-line=party_accounts]").text).to include("on the supplier")

      get page.at("[data-testid=reconciliation] tfoot a")["href"]
      expect(response.body).to include(money(result.ledger_cents))
    end

    it "shows what nothing explains instead of hiding it" do
      Accounting::JournalEntryService.destroy_for_source!(expense("no entry"))
      expect(amounts(match)).to eq(other: -10_000)
    end

    it "has its own tab instead of sitting under the list, and covers the whole company" do
      expense("open")
      income("open in")

      [admin_accounting_expenses_path, admin_accounting_incomes_path].each do |path|
        get path, params: { status: "unpaid" }
        expect(page.at("[data-testid=reconciliation]")).to be_nil

        get page.at("[data-testid=match-tab]")["href"]
        expect(page.at("[data-testid=ledger-balance]").text).to eq(money(10_000))
        expect(page.at("input[name=start_date], input[name=search]")).to be_nil

        get path, params: { tab: "match", search: "nothing like it" }
        expect(page.at("[data-testid=ledger-balance]").text).to eq(money(10_000))
      end
    end
  end
end
