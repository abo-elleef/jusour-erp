# frozen_string_literal: true

require "rails_helper"

RSpec.describe Sales::CustomerInsightsService do
  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:rep) { create(:user, company: company, name: "Rep One") }
  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:bond) { create(:ingredient, company: company, ingredient_category: category, name: "Bond", unit: "pieces") }
  let(:today) { Date.new(2026, 6, 15) }

  before { Current.company = company }

  def client(name, type: "commercial", **attrs)
    create(:customer, company: company, name: name, customer_type: type, **attrs)
  end

  def invoice(customer, date, cents, status: "historical")
    inv = CustomerInvoice.new(company: company, customer: customer, user: owner, salesperson: owner,
      location: location, invoice_date: date)
    inv.customer_invoice_lines.build(ingredient: bond, quantity: 1, unit: bond.unit, unit_price_cents: cents)
    inv.save!
    inv.update_columns(status: status)
    inv
  end

  def credit_note(customer, date, cents)
    note = CreditNote.new(company: company, customer: customer, user: owner, location: location,
      credit_note_date: date, restock: false)
    note.credit_note_lines.build(ingredient: bond, quantity: 1, unit: bond.unit, unit_price_cents: cents)
    note.save!
    note.update_columns(status: "historical")
    note
  end

  def service(from = Date.new(2026, 1, 1), to = Date.new(2026, 6, 1), **opts)
    described_class.new(from, to, today: today, **opts)
  end

  def row(month) = service.monthly.find { |r| r.month == month }

  describe "#monthly" do
    let(:a) { client("Alpha") }
    let(:b) { client("Beta") }
    let(:c) { client("Gamma") }

    before do
      # Alpha: before the range, then Jan, Feb → returning both months.
      invoice(a, Date.new(2025, 12, 5), 1_000)
      invoice(a, Date.new(2026, 1, 10), 2_000)
      invoice(a, Date.new(2026, 1, 20), 4_000)
      invoice(a, Date.new(2026, 2, 3), 1_000)
      # Beta: new in Jan, then gone Feb–Apr (lost in Apr), won back in May.
      invoice(b, Date.new(2026, 1, 15), 5_000)
      invoice(b, Date.new(2026, 5, 2), 3_000)
      # Gamma: new in Mar.
      invoice(c, Date.new(2026, 3, 8), 7_000)
    end

    it "counts a client as new in the month of their first invoice, not when the record was made" do
      c.update_columns(created_at: Date.new(2024, 1, 1))

      expect(row(Date.new(2026, 3, 1)).new_count).to eq(1)
      expect(row(Date.new(2026, 1, 1)).new_count).to eq(1) # Beta; Alpha bought in Dec
    end

    it "splits each month's active clients into new, returning and won back" do
      jan = row(Date.new(2026, 1, 1))
      expect([jan.active, jan.new_count, jan.returning, jan.won_back]).to eq([2, 1, 1, 0])

      may = row(Date.new(2026, 5, 1))
      expect([may.active, may.new_count, may.returning, may.won_back]).to eq([1, 0, 0, 1])

      service.monthly.each { |r| expect(r.active).to eq(r.new_count + r.returning + r.won_back) }
    end

    it "marks a client lost after three empty months" do
      expect(row(Date.new(2026, 4, 1)).lost).to eq(1)  # Beta: Jan, then nothing Feb–Apr
      expect(row(Date.new(2026, 5, 1)).lost).to eq(1)  # Alpha: Feb, then nothing Mar–May
      expect(row(Date.new(2026, 6, 1)).lost).to eq(1)  # Gamma: Mar, then nothing Apr–Jun
    end

    it "does not count a lost month that has not been reached yet" do
      # Beta's May purchase would make them lost in August — after today.
      later = described_class.new(Date.new(2026, 7, 1), Date.new(2026, 8, 1), today: today)
      expect(later.monthly.sum(&:lost)).to eq(0)
    end

    it "splits net sales between new and existing clients, credit notes included" do
      credit_note(b, Date.new(2026, 1, 25), 500)
      credit_note(a, Date.new(2026, 1, 26), 1_000)

      jan = row(Date.new(2026, 1, 1))
      expect(jan.new_sales_cents).to eq(4_500)         # Beta 5,000 − 500
      expect(jan.existing_sales_cents).to eq(5_000)    # Alpha 6,000 − 1,000
      expect(jan.average_invoice_cents).to eq(11_000 / 3)
    end

    it "ignores drafts and void invoices" do
      invoice(c, Date.new(2026, 2, 1), 9_000, status: "draft")
      invoice(c, Date.new(2026, 2, 2), 9_000, status: "void")

      expect(row(Date.new(2026, 3, 1)).new_count).to eq(1)
      expect(row(Date.new(2026, 2, 1)).active).to eq(1)
    end

    it "lists the clients behind a number" do
      names = service.members("won_back", Date.new(2026, 5, 1)).map { |r| r.customer.name }
      expect(names).to eq(["Beta"])
      expect(service.members("won_back", Date.new(2026, 5, 1)).first.period_cents).to eq(3_000)
    end

    it "filters by client type" do
      b.update_columns(customer_type: "regular")

      jan = service(customer_type: "regular").monthly.first
      expect([jan.active, jan.new_count]).to eq([1, 1])
    end

    it "shows a rep without sales:see_all only their own clients" do
      company.update!(feature_overrides: (company.feature_overrides || {}).merge("ar_credit_sales" => true))
      c.update_columns(assigned_user_id: rep.id)

      scoped = service(ownership: Sales::OwnershipScope.for(rep))
      expect(scoped.monthly.sum(&:active)).to eq(1)
      expect(scoped.monthly.find { |r| r.month == Date.new(2026, 3, 1) }.new_count).to eq(1)
    end
  end

  describe "#cohorts" do
    it "shows what share of each first-purchase month bought again later" do
      a = client("Alpha")
      b = client("Beta")
      invoice(a, Date.new(2026, 1, 3), 1_000)
      invoice(b, Date.new(2026, 1, 9), 1_000)
      invoice(a, Date.new(2026, 3, 3), 1_000)

      jan = service.cohorts.first
      expect(jan.month).to eq(Date.new(2026, 1, 1))
      expect(jan.size).to eq(2)
      expect(jan.active_counts.first(3)).to eq([2, 0, 1])
      expect(jan.active_counts.size).to eq(6) # Jan..Jun only
      expect(jan.pct(2)).to eq(50.0)
    end
  end

  describe "#at_risk" do
    it "flags a regular buyer who is overdue but not yet lost" do
      regular = client("Regular")
      [Date.new(2026, 3, 1), Date.new(2026, 3, 11), Date.new(2026, 3, 21), Date.new(2026, 4, 1)].each do |d|
        invoice(regular, d, 1_000)
      end
      steady = client("Steady")
      [Date.new(2026, 5, 20), Date.new(2026, 5, 30), Date.new(2026, 6, 10)].each { |d| invoice(steady, d, 1_000) }

      rows = service.at_risk
      expect(rows.map { |r| r.customer.name }).to eq(["Regular"])
      expect(rows.first.days_quiet).to eq(75)
      expect(rows.first.usual_gap_days).to eq(10)
      expect(rows.first.lost).to be(false)
    end

    it "also lists regulars lost in the last six months, marked lost, but not older ones" do
      lapsed = client("Lapsed")
      [Date.new(2026, 1, 1), Date.new(2026, 1, 11), Date.new(2026, 1, 21)].each { |d| invoice(lapsed, d, 1_000) }
      gone = client("Gone")
      [Date.new(2025, 10, 1), Date.new(2025, 10, 11), Date.new(2025, 11, 21)].each { |d| invoice(gone, d, 1_000) }
      one_off = client("One-off")
      invoice(one_off, Date.new(2026, 2, 1), 9_000)

      rows = service.at_risk
      expect(rows.map { |r| r.customer.name }).to eq(["Lapsed"])
      expect(rows.first.lost).to be(true)
    end

    it "lets the reader pick when a client counts as lost and how far back the list goes" do
      regular = client("Regular")
      [Date.new(2026, 3, 1), Date.new(2026, 3, 11), Date.new(2026, 3, 21), Date.new(2026, 4, 1)].each do |d|
        invoice(regular, d, 1_000)
      end
      gone = client("Gone")
      [Date.new(2025, 10, 1), Date.new(2025, 10, 11), Date.new(2025, 10, 21)].each { |d| invoice(gone, d, 1_000) }

      # Regular last bought in April: lost after 2 months, not after 3.
      expect(service.at_risk(lost_after: 2).map { |r| [r.customer.name, r.lost] }).to eq([["Regular", true]])
      expect(service.at_risk(lost_after: 3).map { |r| [r.customer.name, r.lost] }).to eq([["Regular", false]])
      # Gone last bought in October 2025: only once the list reaches back 12 months.
      expect(service.at_risk(within: 12).map { |r| r.customer.name }).to contain_exactly("Regular", "Gone")
      expect(service.at_risk(within: 3).map { |r| r.customer.name }).to eq(["Regular"])
      # Anything else falls back to the defaults.
      expect(service.at_risk(lost_after: 99, within: 99).map { |r| r.customer.name }).to eq(["Regular"])
    end

    it "narrows to one salesperson's assigned clients, or the unassigned ones" do
      mine = client("Mine", assigned_user: rep)
      theirs = client("Theirs")
      [mine, theirs].each do |c|
        [Date.new(2026, 3, 1), Date.new(2026, 3, 11), Date.new(2026, 3, 21), Date.new(2026, 4, 1)].each { |d| invoice(c, d, 1_000) }
      end

      expect(service(rep: rep.id).at_risk.map { |r| r.customer.name }).to eq(["Mine"])
      expect(service(rep: described_class::UNASSIGNED).at_risk.map { |r| r.customer.name }).to eq(["Theirs"])
      expect(service.at_risk.map { |r| r.customer.name }).to contain_exactly("Mine", "Theirs")
    end
  end

  describe "#concentration" do
    it "gives the top clients' share of the range's net sales" do
      12.times { |i| invoice(client("C#{i}"), Date.new(2026, 2, 1), (i + 1) * 1_000) }

      data = service.concentration
      total = (1..12).sum * 1_000
      expect(data[:total_cents]).to eq(total)
      expect(data[:customer_count]).to eq(12)
      expect(data[:top_10_pct]).to be_within(0.01).of((3..12).sum * 1_000 * 100.0 / total)
      expect(data[:top_fifth_count]).to eq(3)
      expect(data[:rows].first.customer.name).to eq("C11")
      expect(data[:rows].last.cumulative_pct).to be_within(0.01).of(100)
    end
  end

  describe "#new_client_breakdowns" do
    it "groups new clients by rep, type and lead source" do
      invoice(client("Alpha", assigned_user: rep), Date.new(2026, 2, 1), 2_000)
      invoice(client("Beta", type: "regular"), Date.new(2026, 2, 1), 1_000)

      data = service.new_client_breakdowns
      expect(data[:by_rep].map { |r| [r.name, r.count, r.sales_cents] }).to contain_exactly(["Rep One", 1, 2_000], [nil, 1, 1_000])
      expect(data[:by_type].map { |r| [r.key, r.count] }).to contain_exactly(["commercial", 1], ["regular", 1])
      expect(data[:by_source].map { |r| [r.key, r.count] }).to eq([[nil, 2]])
    end
  end
end
