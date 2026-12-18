# frozen_string_literal: true

require "rails_helper"

RSpec.describe Locations::Merge do
  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:source) { create(:location, company: company, name: "Old branch") }
  let(:target) { create(:location, company: company, name: "New branch") }
  let(:day) { Date.new(2026, 11, 2) }
  let(:merge) { described_class.new(source: source, target: target, by: owner) }

  before { Current.company = company }

  def order_at(location, number, status: "completed")
    create(:order, company: company, user: owner, location: location).tap do |order|
      order.update_columns(status: status, order_number: number, business_date: day, placed_at: day.noon)
    end
  end

  def move(ingredient, location, delta, at:)
    StockAdjustment.create!(ingredient: ingredient, location: location, user: owner, quantity_delta: delta,
                            adjustment_type: "cycle_count_correction", maintain_batches: true, unit_cost_cents: 100)
                   .tap { |row| row.update_columns(created_at: at) }
  end

  it "moves the records, deletes the emptied location and writes it in the audit log" do
    order = order_at(source, "7")
    entry = JournalEntry.create!(company: company, created_by: owner, date: day, entry_number: "JE-1",
                                 description: "Sales [daily_sales]", location: source, source_record: source)

    merge.call

    expect(Location.exists?(source.id)).to be false
    expect(order.reload).to have_attributes(location_id: target.id, order_number: "7")
    expect(entry.reload).to have_attributes(location_id: target.id, source_record_id: target.id)
    expect(AuditLogEntry.find_by(action: "location.merge", record_id: target.id).changes_snapshot)
      .to include("merged_location" => "Old branch")
  end

  it "gives a clashing order the next number of that day" do
    order_at(target, "1")
    kept = order_at(target, "2")
    clashing = order_at(source, "2")
    free = order_at(source, "5")

    merge.call

    expect([kept, clashing, free].map { |order| order.reload.order_number }).to eq(%w[2 6 5])
  end

  it "joins two cost-of-sales rows of one day, so a re-post cannot count one twice" do
    category = ExpenseCategory.create!(company: company, name: "COGS", category_type: "other", account_code: "5990")
    rows = { source => 300, target => 500 }.map do |location, cents|
      Expense.create!(company: company, expense_category: category, user: owner, description: "COGS", expense_date: day,
                      amount_cents: cents, recurrence: "one_time", is_auto_generated: true, source_record: location)
    end

    merge.call

    expect(Expense.where(id: rows.map(&:id)).pluck(:source_record_id, :amount_cents)).to eq([[target.id, 800]])
  end

  it "adds stock up, keeps batches equal to the balance and replays the running balances" do
    ingredient = create(:ingredient, company: company, quantity_on_hand: 0)
    first = move(ingredient, target, 10, at: 3.days.ago)
    second = move(ingredient, source, -4, at: 2.days.ago)
    third = move(ingredient, target, 2, at: 1.day.ago)

    expect(merge.stock_preview).to match([a_hash_including(now: 12, arriving: -4, after: 8)])
    merge.call

    expect(IngredientLocation.find_by(ingredient: ingredient, location: target).quantity_on_hand).to eq(8)
    expect(ingredient.reload.quantity_on_hand).to eq(8)
    expect(StockBatch.where(ingredient: ingredient).sum(:quantity_remaining)).to eq(8)
    expect([first, second, third].map { |row| row.reload.balance_after }).to eq([10, 6, 8])
  end

  it "moves an item the target never held, with its batches" do
    ingredient = create(:ingredient, company: company, quantity_on_hand: 0)
    move(ingredient, source, 5, at: 1.day.ago)

    merge.call

    expect(IngredientLocation.find_by(ingredient: ingredient, location: target).quantity_on_hand).to eq(5)
    expect(StockBatch.find_by(ingredient: ingredient)).to have_attributes(location_id: target.id, quantity_remaining: 5)
  end

  it "carries staff access over without doubling it, and switches moved registers and printers off" do
    both = create(:user, company: company)
    only_source = create(:user, company: company)
    [[both, source], [both, target], [only_source, source]].each { |user, location| UserLocation.create!(user: user, location: location) }
    printer = Printer.create!(company: company, location: source, name: "Kitchen", printer_type: "kitchen",
                              connection_type: "network", host: "192.168.1.9", paper_width: "80mm", is_default: true)
    Workstation.create!(company: company, location: target, name: "Till")
    till = Workstation.create!(company: company, location: source, name: "Till")

    merge.call

    expect(UserLocation.where(user: [both, only_source]).pluck(:user_id, :location_id))
      .to contain_exactly([both.id, target.id], [only_source.id, target.id])
    expect(printer.reload).to have_attributes(location_id: target.id, active: false, is_default: false)
    expect(till.reload).to have_attributes(location_id: target.id, active: false, name: "Till (Old branch)")
  end

  describe "refusing" do
    def refused(key)
      expect { merge.call }.to raise_error(described_class::Error, I18n.t("admin.locations.merge.refused.#{key}"))
      expect(Location.exists?(source.id)).to be true
    end

    it "an inactive target" do
      target.update_columns(active: false)
      refused(:target_inactive)
    end

    it "another company's location" do
      target.update_columns(company_id: create(:company).id)
      refused(:target_required)
    end

    it "a kitchen taking over a branch that sold" do
      order_at(source, "1")
      target.update_columns(location_type: "central_kitchen")
      refused(:needs_branch)
    end

    it "an open drawer" do
      drawer = CashDrawerSession.new(company: company, user: owner, location: source, session_date: day, status: "open")
      drawer.save!(validate: false)
      refused(:open_drawer)
    end

    it "an unfinished stock transfer" do
      StockTransfer.new(company: company, from_location: source, to_location: target, requested_by: owner,
                        transfer_number: "T-1", status: "awaiting_receipt", requested_at: Time.current,
                        transferred_on: Date.current).save!(validate: false)
      refused(:open_transfers)
    end
  end

  it "changes nothing when the emptied location cannot be deleted" do
    order = order_at(source, "3")
    allow_any_instance_of(Location).to receive(:history?).and_return(true)

    expect { merge.call }.to raise_error(described_class::Error)
    expect(order.reload.location_id).to eq(source.id)
  end
end
