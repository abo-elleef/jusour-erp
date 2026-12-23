# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Expense and income category pages", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner)   { create(:user, :owner, company: company) }
  # First, so the categories below are numbered within this company.
  before { Current.company = company }

  let!(:maadi)  { create(:location, company: company, name: "Maadi") }
  let!(:rent)   { ExpenseCategory.create!(name: "Rent", category_type: "rent", company: company) }
  let!(:rent_a) { ExpenseCategory.create!(name: "Rent Maadi", category_type: "rent", company: company) }
  let!(:system_category) { ExpenseCategory.create!(name: "COGS", category_type: "cogs", system_managed: true, company: company) }
  let!(:tips)   { IncomeCategory.create!(name: "Tips", category_type: "other", company: company) }
  let(:range)   { { start_date: "2026-11-01", end_date: "2026-11-20" } }

  before do
    Current.company = company
    sign_in owner
  end

  def spend(category, pounds, date, **attrs)
    Expense.create!(expense_category: category, user: owner, description: "Paid #{pounds}", amount_cents: pounds * 100,
                    expense_date: date, company: company, **attrs)
  end

  def body = Nokogiri::HTML(response.body)
  def text_of(css) = body.css(css).map { |node| node.text.squish }

  describe "the list" do
    before do
      spend(rent, 1_100, "2026-11-01")
      spend(rent, 1_000, "2026-10-01")
      spend(rent, 7_777, "2026-10-25") # after the same days of last month
      spend(rent_a, 300, "2026-11-05", location: maadi)
    end

    it "shows each category beside the same days of the month before" do
      get admin_accounting_expense_categories_path(range)
      row = text_of("[data-testid=categories-table] tbody tr").find { |r| r.include?("Rent 5") || r.start_with?("⠿ Rent") }
      expect(row).to include("1,100").and include("1,000").and include("+100").and include("+10%")
      expect(response.body).not_to include("7,777")
      expect(text_of("[data-testid=categories-total]").first).to include("1,400")
    end

    it "still opens from an old link sorted by the dropped last-entry column" do
      get admin_accounting_expense_categories_path(range.merge(sort: "last", dir: "asc"))
      expect(response).to have_http_status(:ok)
      widths = body.css("[data-testid=categories-table] tr").map { |tr| tr.css("th,td").sum { |c| (c["colspan"] || 1).to_i } }
      expect(widths.uniq.size).to eq(1)
    end

    it "explains the share beside its heading" do
      get admin_accounting_expense_categories_path(range)
      expect(text_of("[data-testid=categories-table] thead [role=tooltip]")).to eq([I18n.t("accounting.category_pages.share_hint.expense")])
    end

    it "opens with a name filter typed into the address as plain text" do
      get admin_accounting_expense_categories_path(q: "Rent")
      expect(response).to have_http_status(:ok)
    end

    it "leaves out a percentage next to almost nothing" do
      spend(system_category, 1, "2026-10-01")
      spend(system_category, 5_000, "2026-11-01")
      get admin_accounting_expense_categories_path(range)
      expect(response.body).to include("+4,999").and satisfy { |html| html.exclude?("499900%") }
    end

    it "opens the entries behind a figure and the category's page" do
      get admin_accounting_expense_categories_path(range)
      hrefs = body.css("[data-testid=categories-table] a").map { |a| a["href"] }
      expect(hrefs).to include(a_string_including("/expenses?category_id=#{rent.id}"), a_string_including("/expense_categories/#{rent.id}?"))
    end

    it "compares with chosen dates, narrows to a branch and sorts" do
      get admin_accounting_expense_categories_path(range.merge(compare: "custom", compare_start: "2026-10-20", compare_end: "2026-10-31"))
      expect(response.body).to include("7,777")

      get admin_accounting_expense_categories_path(range.merge(location_id: maadi.id))
      expect(text_of("[data-testid=categories-total]").first).to include("300").and satisfy { |t| t.exclude?("1,400") }

      get admin_accounting_expense_categories_path(range.merge(sort: "total", dir: "desc"))
      names = body.css("[data-testid=categories-table] tbody tr a[href*='expense_categories/']").map(&:text).reject(&:blank?).map(&:squish)
      expect(names.first(2)).to eq(["Rent", "Rent Maadi"])
      expect(body.css("[data-controller=sortable-list]")).to be_empty
    end

    it "lists income categories the same way" do
      Income.create!(income_category: tips, user: owner, description: "Tip", amount_cents: 45_600, income_date: "2026-11-03", company: company)
      get admin_accounting_income_categories_path(range)
      expect(response.body).to include("456")
    end
  end

  describe "a category's page" do
    before do
      spend(rent, 1_100, "2026-11-01", location: maadi)
      spend(rent, 400, "2026-11-02")
      spend(rent, 1_000, "2026-10-01", location: maadi)
      Budget.create!(expense_category: rent, year: 2026, month: 11, amount_cents: 123_400, company: company)
    end

    it "compares the period, splits it by branch and shows the months" do
      get admin_accounting_expense_category_path(rent, range)
      comparison = text_of("[data-testid=category-comparison] tbody tr")
      expect(comparison.first).to include("1,500").and include("1,000").and include("+50%")
      expect(comparison.last).to include("100.0%")
      branches = text_of("[data-testid=category-branches] tbody tr")
      expect(branches.first).to include("Maadi").and include("1,100").and include("+10%")
      expect(branches.last).to include("400")
      months = text_of("[data-testid=category-months] tbody tr")
      expect(months.size).to eq(12)
      expect(months.first).to include(I18n.l(Date.new(2026, 11, 1), format: "%B %Y")).and include("1,500").and include("1,234")
    end

    it "lists its entries, sorted by amount when asked" do
      get admin_accounting_expense_category_path(rent, range.merge(tab: "entries", sort: "amount", dir: "asc"))
      rows = text_of("[data-testid=category-entries] tbody tr")
      expect(rows.size).to eq(2)
      expect(rows.first).to include("Paid 400")
    end

    it "opens for an empty category, a system one and an income one" do
      [admin_accounting_expense_category_path(rent_a, range), admin_accounting_expense_category_path(system_category),
       admin_accounting_income_category_path(tips, range), admin_accounting_income_category_path(tips, tab: "entries"),
       admin_accounting_income_category_path(tips, tab: "history")].each do |path|
        get path
        expect(response).to have_http_status(:ok), path
      end
    end

    it "is linked from the expenses list" do
      get admin_accounting_expenses_path(range)
      expect(body.css("a[href='#{admin_accounting_expense_category_path(rent)}']").text).to include("Rent")
    end
  end

  describe "without the permission for expenses" do
    before { allow_any_instance_of(User).to receive(:can?) { |_, key| key != "accounting:transactions" } }

    it "shows names without figures and no category page" do
      spend(rent, 1_100, "2026-11-01")
      get admin_accounting_expense_categories_path(range)
      expect(response.body).to include("Rent")
      expect(response.body).not_to include("1,100")
      get admin_accounting_expense_category_path(rent)
      expect(response).not_to have_http_status(:ok)
    end
  end

  describe "merging" do
    it "suggests the branch a category is named after and keeps system ones out" do
      spend(rent_a, 100, "2026-11-01")
      get merge_admin_accounting_expense_categories_path(ids: [rent.id, rent_a.id, system_category.id])
      expect(body.css("#branch_#{rent_a.id} option[selected]").text).to eq("Maadi")
      expect(body.css("input[type=radio]").size).to eq(2)
      expect(body.css("#add_category option").map(&:text)).not_to include("COGS")
    end

    it "merges and opens the kept category, with the merge in its history" do
      moved = spend(rent_a, 100, "2026-11-01")
      post merge_admin_accounting_expense_categories_path,
        params: { ids: [rent.id, rent_a.id], keep: rent.id, name: "All rent", branches: { rent_a.id => maadi.id } }
      expect(response).to redirect_to(admin_accounting_expense_category_path(rent))
      expect(moved.reload).to have_attributes(expense_category_id: rent.id, location_id: maadi.id)

      get admin_accounting_expense_category_path(rent, tab: "history")
      expect(response.body).to include("All rent").and include("Rent Maadi")
    end

    it "says why it cannot and keeps the choices" do
      post merge_admin_accounting_expense_categories_path, params: { ids: [rent.id, rent_a.id], keep: rent.id, name: "COGS" }
      follow_redirect!
      expect(response.body).to include("COGS")
      expect(body.css("input[type=radio]").size).to eq(2)
      expect(ExpenseCategory.exists?(rent_a.id)).to be true
    end

    it "is for those who may delete a category" do
      allow_any_instance_of(AccountingPolicy).to receive(:destroy?).and_return(false)
      post merge_admin_accounting_expense_categories_path, params: { ids: [rent.id, rent_a.id], keep: rent.id }
      expect(ExpenseCategory.exists?(rent_a.id)).to be true
      get admin_accounting_expense_categories_path
      expect(body.css("#merge-categories")).to be_empty
    end

    it "merges income categories" do
      other = IncomeCategory.create!(name: "Extra tips", category_type: "other", company: company)
      extra = IncomeCategory.create!(name: "More tips", category_type: "other", company: company)
      post merge_admin_accounting_income_categories_path, params: { ids: [other.id, extra.id], keep: other.id, name: "Extra tips" }
      expect(response).to redirect_to(admin_accounting_income_category_path(other))
      expect(IncomeCategory.exists?(extra.id)).to be false
    end
  end
end
