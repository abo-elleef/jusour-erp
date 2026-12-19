# frozen_string_literal: true

require "rails_helper"

# A voucher paid straight to a category: the form, the correction, and every
# page that adds up a category.
RSpec.describe "Vouchers for a category", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner)   { create(:user, :owner, company: company) }
  let(:branch)  { create(:location, company: company, name: "Maadi") }
  let(:cash) do
    Treasury.create!(name: "Cash", treasury_type: "cash_drawer", balance_cents: 100_000,
                     opening_balance_cents: 100_000, company: company)
  end
  let!(:rent)  { ExpenseCategory.create!(name: "Rent", category_type: "rent", account_code: 5901, position: 1, company: company) }
  let!(:fuel)  { ExpenseCategory.create!(name: "Fuel", category_type: "other", account_code: 5902, position: 2, company: company) }
  let!(:system_category) do
    ExpenseCategory.create!(name: "Vendor buys", category_type: "cogs", account_code: 5903, position: 3, system_managed: true, company: company)
  end
  let!(:catering) { IncomeCategory.create!(name: "Catering", category_type: "catering", position: 1, company: company) }
  let(:day) { Date.new(2026, 10, 5) }
  let(:range) { { start_date: "2026-10-01", end_date: "2026-10-31" } }

  before do
    Current.company = company
    sign_in owner
  end

  def issue(direction: "payment", kind: "category", voucher: {}, **params)
    post admin_accounting_vouchers_path, params: {
      voucher_for: kind,
      voucher: { direction: direction, treasury_id: cash.id, voucher_date: day.to_s, amount_pounds: "300",
                 notes: "October", category_id: (direction == "payment" ? rent : catering).id }.merge(voucher)
    }.merge(params).compact
    Current.company = company
  end

  def body = Nokogiri::HTML(response.body)

  describe "the form" do
    it "asks what the voucher is for and picks nothing" do
      get new_admin_accounting_voucher_path(direction: "payment")

      expect(body.css("input[name=voucher_for]").map { |i| [i["value"], i["checked"]] })
        .to eq([["category", nil], ["document", nil], ["account", nil]])
      expect(body.css("fieldset[data-kinds]").map { |f| f["disabled"] }).to all(be_present)
      expect(response.body).to include("Rent").and include("Fuel")
      expect(response.body).not_to include("Vendor buys")
    end

    it "offers income categories on a receipt" do
      get new_admin_accounting_voucher_path(direction: "receipt")
      expect(response.body).to include("Catering")
      expect(response.body).not_to include("Rent")
    end

    it "knows the answer when a page links in with a document or a party" do
      { { settles: "oldest_first", party: "User:#{owner.id}" } => "document",
        { party: "User:#{owner.id}" } => "account" }.each do |params, kind|
        get new_admin_accounting_voucher_path(direction: "payment", **params)
        expect(body.at_css("input[name=voucher_for][checked]")["value"]).to eq(kind)
      end
    end
  end

  describe "issuing" do
    it "pays a category, with its branch, typed name and receipt" do
      photo = Rack::Test::UploadedFile.new(StringIO.new("img"), "image/png", original_filename: "r.png")
      issue(voucher: { location_id: branch.id, counterparty: "Landlord", receipt_image: photo })

      voucher = Voucher.sole
      expect(response).to redirect_to(admin_accounting_voucher_path(voucher))
      expect(voucher).to have_attributes(category: rent, location: branch, counterparty: "Landlord", party: nil)
      expect(voucher.receipt_image).to be_attached
      expect(cash.reload.balance_cents).to eq(70_000)
      expect(Expense.count).to eq(0)
    end

    it "receives into an income category" do
      issue(direction: "receipt")
      expect(Voucher.sole.category).to eq(catering)
      expect(cash.reload.balance_cents).to eq(130_000)
    end

    it "keeps only what belongs to the kind that was picked" do
      expense = Expense.create!(expense_category: rent, user: owner, company: company, description: "Bill",
                                amount_cents: 30_000, expense_date: day)
      issue(voucher: { party_selection: "User:#{owner.id}" }, settles: "Expense:#{expense.id}")
      expect(Voucher.sole).to have_attributes(category: rent, party: nil)
      expect(expense.reload.outstanding_cents).to eq(30_000)

      issue(kind: "document", voucher: { location_id: branch.id }, settles: "Expense:#{expense.id}")
      expect(Voucher.order(:created_at).last).to have_attributes(category: nil, location: nil)
      expect(expense.reload.outstanding_cents).to eq(0)
    end

    it "comes back ready for the next one when asked" do
      issue(add_another: "1")
      expect(response).to redirect_to(new_admin_accounting_voucher_path(
        direction: "payment", voucher_for: "category", voucher_date: day, treasury_id: cash.id
      ))
      follow_redirect!
      expect(body.at_css("input[name='voucher[voucher_date]']")["value"]).to eq(day.to_s)
      expect(body.at_css("input[name='voucher[treasury_id]']")["value"]).to eq(cash.id)
      expect(body.at_css("input[name=voucher_for][checked]")["value"]).to eq("category")
      expect(body.at_css("input[name='voucher[amount_pounds]']")["value"]).to be_blank
    end

    it "writes nothing until it knows what the money was for" do
      rent.update!(requires_location: true)
      { { kind: nil } => "pick_kind",
        { voucher: { category_id: "" } } => "pick_category",
        { voucher: { category_id: system_category.id } } => "pick_category",
        { voucher: { category_id: catering.id } } => "pick_category",
        { kind: "document" } => "pick_document",
        { kind: "account" } => "pick_party",
        {} => nil, # the branch this category needs
        { voucher: { category_id: fuel.id, notes: "" } } => nil }.each do |params, key|
        issue(**params)
        expect(response).to have_http_status(:unprocessable_entity)
        expect(body.text).to include(I18n.t("accounting.vouchers.errors.#{key}")) if key
      end
      expect(Voucher.count).to eq(0)
      expect(cash.reload.balance_cents).to eq(100_000)
    end
  end

  describe "putting it right" do
    let(:voucher) { issue && Voucher.sole }

    it "moves the cost to another category and branch, and keeps the history" do
      get edit_admin_accounting_voucher_path(voucher)
      expect(response).to have_http_status(:ok)

      patch admin_accounting_voucher_path(voucher),
            params: { voucher: { category_id: fuel.id, location_id: branch.id, notes: "Generator", amount_pounds: "1" } }
      Current.company = company

      expect(voucher.reload).to have_attributes(category: fuel, location: branch, notes: "Generator", amount_cents: 30_000)
      entry = JournalEntry.for_source(voucher).sole
      expect(entry.location).to eq(branch)
      expect(entry.lines.map(&:account_code)).to contain_exactly(fuel.account_code, cash.account_code)
      expect(cash.reload.balance_cents).to eq(70_000)
      expect(TreasuryTransaction.where(source_record: voucher).sole.description).to include("Generator")

      get admin_accounting_voucher_path(voucher)
      expect(response.body).to include("Maadi", I18n.t("accounting.audit_history.title"))
    end

    it "refuses no category, and says so on the page" do
      patch admin_accounting_voucher_path(voucher), params: { voucher: { category_id: "", notes: "x" } }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(voucher.reload.category).to eq(rent)
    end

    it "is not offered on a voided voucher or one that pays a document" do
      voucher.void_by_hand!(user: owner)
      expense = Expense.create!(expense_category: rent, user: owner, company: company, treasury: cash,
                                description: "Bill", amount_cents: 1_000, expense_date: day)
      paying = expense.payment_allocations.sole.payment

      [voucher, paying].each do |one|
        expect(VoucherPolicy.new(owner, one).update?).to be(false)
        patch admin_accounting_voucher_path(one), params: { voucher: { category_id: fuel.id, notes: "x" } }
        Current.company = company
        expect(one.reload.category).not_to eq(fuel)
      end
    end
  end

  it "is voided by the same permission as every other voucher" do
    issue
    voucher = Voucher.sole
    people = %w[accountant manager].map { |role| create(:user, role: role, company: company) }
    expect(people.map { |person| VoucherPolicy.new(person, voucher).destroy? })
      .to eq(people.map { |person| person.can?("accounting:void_documents") })
  end

  describe "the pages that add up a category" do
    before do
      Expense.create!(expense_category: rent, user: owner, company: company, treasury: cash, description: "Old way",
                      amount_cents: 10_000, expense_date: day)
      issue(voucher: { location_id: branch.id })
    end

    let(:voucher) { Voucher.direct.sole }

    it "lists it with the expenses, linked to the voucher, in the totals and the file" do
      get admin_accounting_expenses_path(range)
      expect(response.body).to include("Old way", voucher.number, admin_accounting_voucher_path(voucher), "400.00")
      expect(response.body).not_to include(admin_accounting_expense_path(voucher.id))

      get admin_accounting_expenses_path(range.merge(location_id: branch.id))
      expect(response.body).to include(voucher.number)
      expect(response.body).not_to include("Old way")

      get admin_accounting_expenses_path(range.merge(q: { description_or_expense_category_name_cont: "October" }))
      expect(response.body).to include(voucher.number)

      get admin_accounting_expenses_path(range.merge(format: :csv))
      expect(response.body).to include("Old way", voucher.number)
    end

    it "lists a receipt with the incomes" do
      issue(direction: "receipt")
      get admin_accounting_incomes_path(range)
      expect(response.body).to include(Voucher.receipts.sole.number, "Catering")
    end

    it "counts in category analysis, budgets and profit against cash, until it is voided" do
      figures = lambda do
        analysis = Accounting::CategoryAnalysisService.new(start_date: day.beginning_of_month, end_date: day.end_of_month).call
        bridge = Accounting::ProfitVsCashService.new(start_date: day.beginning_of_month, end_date: day.end_of_month)
        get admin_accounting_budgets_path(year: 2026)
        Current.company = company
        [analysis.expense_cents, bridge.ledger_only_expenses_cents, bridge.residual_cents,
         controller.view_assigns["actuals"][[rent.id, 10]]]
      end

      expect(figures.call).to eq([40_000, 0, 0, 40_000])
      voucher.void_by_hand!(user: owner)
      expect(figures.call).to eq([10_000, 0, 0, 10_000])
    end

    it "shows its category and branch on the list, the search, the file, the page and both prints" do
      [admin_accounting_vouchers_path(range), admin_accounting_vouchers_path(range.merge(search: "Rent")),
       admin_accounting_vouchers_path(range.merge(location_id: branch.id)),
       admin_accounting_vouchers_path(range.merge(format: :csv)), admin_accounting_voucher_path(voucher),
       print_admin_accounting_voucher_path(voucher, size: "a4"),
       print_admin_accounting_voucher_path(voucher, size: "80mm")].each do |path|
        get path
        expect(response.body).to include(voucher.number, "Rent", "Maadi"), path
      end
      expect(response.body).not_to include(I18n.t("accounting.vouchers.on_account"))
    end

    it "keeps its treasury from being deleted" do
      Expense.sole.destroy!
      delete admin_accounting_treasury_path(cash)
      expect(Treasury.exists?(cash.id)).to be(true)
    end
  end
end
