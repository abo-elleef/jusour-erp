# frozen_string_literal: true

require "rails_helper"

# The amount typed in the search box of the expenses, incomes and vouchers lists.
RSpec.describe AmountSearchable do
  let(:company)  { Current.company }
  let(:owner)    { create(:user, :owner, company: company) }
  let(:cash) do
    Treasury.create!(name: "Cash", treasury_type: "cash_drawer", balance_cents: 10_000_000,
                     opening_balance_cents: 10_000_000, company: company)
  end

  shared_examples "a list searched by amount" do
    before { [150_000, 150_050, 15_000, 1_500_000].each { |cents| record(cents) } }

    def found(term) = movements.search_text(term).pluck(:amount_cents).sort

    it "finds a whole number with or without piastres, and nothing that merely contains it" do
      expect(found("1500")).to eq([150_000, 150_050])
    end

    it "finds the exact amount when piastres are typed" do
      expect(found("1500.00")).to eq([150_000])
      expect(found("1500.5")).to eq([150_050])
    end

    it "reads thousands separators and Arabic digits" do
      expect(found("1,500.50")).to eq([150_050])
      expect(found("١٬٥٠٠٫٥٠")).to eq([150_050])
      expect(found("١٥٠")).to eq([15_000])
    end

    it "finds nothing for leading zeros, malformed or huge numbers" do
      ["0150", "15,00", "1.500.0", "999999999999", "01055550000", "9" * 40].each do |term|
        expect(found(term)).to eq([]), "#{term} found something"
      end
    end

    it "still finds by category name, and keeps the other filters" do
      expect(found("zcat").size).to eq(4)
      expect(movements.where(treasury_id: nil).search_text("1500")).to be_empty
      expect(movements.includes(:user, :treasury).search_text("1500").to_a.size).to eq(2)
    end
  end

  def voucher(direction, category, cents)
    ::Accounting::RecordVoucherService.new(direction: direction, treasury: cash, user: owner,
                                           amount_cents: cents, category: category, notes: "Paper").call
  end

  describe ExpenseMovement do
    let(:movements) { described_class.all }
    let(:category) { ExpenseCategory.create!(name: "Zcat", category_type: "other", position: 1, company: company) }

    def record(cents)
      Expense.create!(expense_category: category, amount_cents: cents, expense_date: Date.current,
                      description: "Paper", recurrence: "one_time", user: owner, treasury: cash,
                      is_auto_generated: false, company: company)
    end

    it_behaves_like "a list searched by amount"

    it "finds a voucher paid straight to a category too" do
      paid = voucher(Voucher::PAYMENT, category, 77_700)
      expect(described_class.search_text("777").map(&:voucher_id)).to eq([paid.id])
    end
  end

  describe IncomeMovement do
    let(:movements) { described_class.all }
    let(:category) { IncomeCategory.create!(name: "Zcat", category_type: "other", position: 1, company: company) }

    def record(cents)
      Income.create!(income_category: category, amount_cents: cents, income_date: Date.current,
                     description: "Event", recurrence: "one_time", user: owner, treasury: cash,
                     is_auto_generated: false, company: company)
    end

    it_behaves_like "a list searched by amount"
  end

  describe Voucher do
    let(:movements) { described_class.all }
    let(:category) { ExpenseCategory.create!(name: "Zcat", category_type: "other", position: 1, company: company) }

    def record(cents) = voucher(Voucher::PAYMENT, category, cents)

    it_behaves_like "a list searched by amount"
  end
end
