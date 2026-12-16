# frozen_string_literal: true

require "rails_helper"

RSpec.describe "DayReview doors" do
  include ActiveSupport::Testing::TimeHelpers

  let(:company) { create(:company, timezone: "Cairo") }
  let(:north) { create(:location, company: company, name: "North") }
  let(:south) { create(:location, company: company, name: "South") }
  let(:sara) { create(:user, company: company, name: "Sara") }
  let(:till) { Treasury.create!(company: company, name: "Till", treasury_type: "cash_drawer", balance_cents: 0, opening_balance_cents: 0) }
  let(:day) { Date.new(2026, 11, 27) }

  def order(status: "completed", on: day, at: north, total: 1000, discount: 0, number: "1", edits: 0)
    create(:order, user: sara, company: company, location: at, status: status, business_date: on, order_number: number,
                   subtotal_cents: total, discount_cents: discount, total_cents: total - discount, edit_count: edits,
                   placed_at: on.in_time_zone.change(hour: 14))
  end

  def drawer(status:, variance: nil, at: north)
    CashDrawerSession.create!(company: company, user: sara, treasury: till, location: at, session_date: day,
                              opening_float_cents: 0, status: status, variance_cents: variance,
                              expected_cash_cents: (10_000 unless status == "open"),
                              counted_cash_cents: variance && 10_000 + variance,
                              closed_at: status == "open" ? nil : day.in_time_zone.change(hour: 23))
  end

  before { Current.company = company }

  around { |example| Time.use_zone("Cairo") { example.run } }

  describe DayReview::Doors::Sales do
    it "shows the same figures as the Sales report for the day and branch" do
      order(total: 3000, discount: 500, number: "1")
      order(total: 2000, number: "2", at: south)
      order(total: 9000, number: "3", on: day - 1)

      [nil, [north.id]].each do |branches|
        door = described_class.new(date: day, location_ids: branches)
        report = Accounting::SalesReportService.new(day, day, location_id: branches).summary
        values = door.figures.to_h { |f| [f.key, f.value] }

        expect(values).to eq(net_sales: report[:net_sales_cents], orders: report[:order_count],
                             avg_ticket: report[:average_ticket_cents], discounts: report[:discount_cents])
      end
      expect(described_class.new(date: day).figures.find { |f| f.key == :net_sales }.value).to eq(4500)
    end

    it "flags voids, refunds, orders left open and edited orders, each opening its filter" do
      voided = order(status: "cancelled", number: "1")
      paid = order(number: "2", edits: 1)
      order(status: "ready", number: "3")
      at_noon = day.in_time_zone.change(hour: 12)
      voided.order_events.create!(event_type: "void", user: sara, description: "Wrong order", created_at: at_noon)
      paid.order_events.create!(event_type: "refund", user: sara, description: "Refunded 300 cents: cold", created_at: at_noon)

      flags = described_class.new(date: day).flags.to_h { |f| [f.key, [f.count, f.cents, f.filter]] }

      expect(flags).to eq(voids: [1, 1000, "exceptions"], refunds: [1, 300, "exceptions"],
                          open_orders: [1, nil, "open"], edited_orders: [1, nil, "edited"])
    end

    it "lists the day's orders by filter, leaving out drafts and never-placed cancels" do
      completed = order(number: "1", discount: 100)
      open = order(status: "in_progress", number: "2")
      voided = order(status: "cancelled", number: "3")
      order(status: "cancelled", number: nil)
      order(status: "draft", number: nil)
      order(number: "4", on: day - 1)

      door = described_class.new(date: day)

      expect(door.rows(filter: "all")).to contain_exactly(completed, open, voided)
      expect(door.rows(filter: "completed")).to eq([completed])
      expect(door.rows(filter: "open")).to eq([open])
      expect(door.rows(filter: "cancelled")).to eq([voided])
      expect(door.rows(filter: "discounted")).to eq([completed])
      expect(door.totals(filter: "all")).to eq(cents: 2900, discount_cents: 100)
    end
  end

  describe DayReview::Doors::Cash do
    it "sums closed drawers and flags short, over and still-open ones" do
      drawer(status: "counted", variance: -500)
      drawer(status: "counted", variance: 200, at: south)
      drawer(status: "counted", variance: 0)
      drawer(status: "open")

      door = described_class.new(date: day)

      expect(door.figures.to_h { |f| [f.key, f.value] })
        .to eq(drawers: 4, expected: 30_000, counted: 29_700, variance: -300)
      expect(door.flags.to_h { |f| [f.key, [f.count, f.cents, f.filter]] })
        .to eq(short_drawers: [1, 500, "short"], over_drawers: [1, 200, "over"], open_drawers: [1, nil, "open"])
      expect(door.rows(filter: "short").map(&:variance_cents)).to eq([-500])
      expect(described_class.new(date: day, location_ids: [south.id]).rows(filter: "all").count).to eq(1)
    end
  end

  describe "back-office doors" do
    let(:cash) { Treasury.create!(company: company, name: "Safe", treasury_type: "safe", balance_cents: 0, opening_balance_cents: 0) }
    let(:customer) { create(:customer, company: company) }
    let(:supplier) { Supplier.create!(name: "Fresh Farms", lead_time_days: 2, company: company) }
    # Inside the business day of +day+ (start hour 06:00) and the morning after it.
    let(:during_day) { day.in_time_zone.change(hour: 15) }
    let(:next_morning) { (day + 1).in_time_zone.change(hour: 3) }

    def voucher(direction, cents, on: day, entered: during_day, **attrs)
      v = Voucher.create!(company: company, direction: direction, treasury: cash, user: sara, amount_cents: cents,
                          voucher_date: on, **attrs)
      v.update_columns(created_at: entered)
      v
    end

    def invoice(cents, status: "confirmed", on: day, entered: during_day, **cols)
      inv = CustomerInvoice.create!(company: company, customer: customer, user: sara, location: north, invoice_date: on)
      inv.update_columns(status: status, total_cents: cents, created_at: entered, confirmed_at: entered, **cols)
      inv
    end

    def credit_note(cents, status: "confirmed", on: day, entered: during_day)
      note = CreditNote.create!(company: company, customer: customer, user: sara, location: north, credit_note_date: on, status: "draft")
      note.update_columns(status: status, total_cents: cents, created_at: entered, confirmed_at: entered)
      note
    end

    def vendor_invoice(cents, on: day, entered: during_day, draft: false, number: SecureRandom.hex(3))
      inv = VendorInvoice.create!(company: company, supplier: supplier, user: sara, location: north, invoice_number: number,
                                  invoice_date: on, received_on: on)
      inv.update_columns(total_cents: cents, draft: draft, created_at: entered)
      inv
    end

    describe DayReview::Doors::Vouchers do
      it "totals non-voided vouchers by voucher date, as the Vouchers page does, and flags voids and back-dating" do
        voucher("receipt", 5_000)
        voucher("payment", 2_000)
        voucher("receipt", 900, voided_at: during_day, voided_by: sara, voided_reason: "typo")
        voucher("receipt", 7_000, backfilled_at: Time.current)
        late = voucher("payment", 300, on: day - 3)
        voucher("receipt", 100, on: day - 3, entered: next_morning + 1.day)

        door = described_class.new(date: day)

        expect(door.figures.to_h { |f| [f.key, f.value] }).to eq(received: 12_000, paid: 2_000, vouchers: 3)
        expect(door.flags.to_h { |f| [f.key, [f.count, f.cents, f.filter]] })
          .to eq(voided_vouchers: [1, 900, "voided"], back_dated_vouchers: [1, 300, "back_dated"])
        expect(door.rows(filter: "back_dated")).to eq([late])
        expect(door.totals(filter: "voided")).to eq(received_cents: 900, paid_cents: 0)
      end

      it "counts a voucher entered after midnight but before the day starts as that day's work" do
        early = voucher("payment", 400, on: day - 5, entered: next_morning)
        expect(described_class.new(date: day).rows(filter: "back_dated")).to eq([early])
      end
    end

    describe DayReview::Doors::Receivables do
      it "totals realized invoices and notes by document date, with collections from that day's vouchers" do
        paid = invoice(10_000)
        invoice(4_000, status: "pending_payment_confirmation")
        invoice(2_500, status: "void", voided_at: during_day)
        invoice(9_999, status: "draft")
        credit_note(1_500)
        receipt = voucher("receipt", 6_000)
        PaymentAllocation.create!(company: company, payment: receipt, settles: paid, amount_cents: 6_000)
        old = invoice(800, on: day - 2)

        door = described_class.new(date: day)

        expect(door.figures.to_h { |f| [f.key, f.value] }).to eq(invoiced: 10_000, invoices: 1, credit_notes: 1_500, collected: 6_000)
        expect(door.flags.to_h { |f| [f.key, [f.count, f.cents, f.filter]] })
          .to eq(voided_invoices: [1, 2_500, "voided"], pending_invoices: [1, 4_000, "pending"],
                 back_dated_documents: [1, nil, "back_dated"])
        expect(door.rows(filter: "back_dated")).to eq([old])
        expect(door.rows(filter: "invoices").map(&:total_cents)).to contain_exactly(10_000, 4_000, 2_500)
      end
    end

    describe DayReview::Doors::Payables do
      it "totals posted supplier invoices by invoice date and lists drafts and back-dated ones" do
        vendor_invoice(12_000)
        draft = vendor_invoice(3_000, draft: true)
        late = vendor_invoice(700, on: day - 4)

        door = described_class.new(date: day)

        expect(door.figures.to_h { |f| [f.key, f.value] }).to eq(purchased: 12_000, invoices: 1, credit_notes: 0, paid: 0)
        expect(door.rows(filter: "drafts")).to eq([draft])
        expect(door.rows(filter: "back_dated")).to eq([late])
        expect(door.flags.map(&:key)).to eq(%i[draft_vendor_invoices back_dated_documents])
      end
    end
  end

  describe DayReview::Doors::Inventory do
    let(:ingredient) { create(:ingredient, company: company, name: "Flour", cost_per_unit_cents: 100) }

    def move(delta, type, cost: 100, at: day.in_time_zone.change(hour: 15), source: nil)
      adj = StockAdjustment.create!(ingredient: ingredient, user: sara, location: north, quantity_delta: delta,
                                    adjustment_type: type, maintain_batches: false, source: source)
      adj.update_columns(created_at: at, unit_cost_cents: cost)
      adj
    end

    it "values waste and count corrections at the cost each movement recorded" do
      move(-3, "waste_spoilage", cost: 200)                      # waste 6.00
      move(-5, "cycle_count_correction")                         # deficit 5.00
      move(2, "manual_add")                                      # surplus 2.00
      move(-1, "customer_sale")                                  # not a decision: left out
      move(-9, "waste_prep", at: (day - 1).in_time_zone.change(hour: 15))

      door = described_class.new(date: day)
      values = door.figures.to_h { |f| [f.key, f.value] }

      expect(values.slice(:count_shortage, :count_surplus, :waste, :transfers))
        .to eq(count_shortage: 500, count_surplus: 200, waste: 600, transfers: 0)
      expect(door.flags.to_h { |f| [f.key, [f.count, f.cents, f.filter]] })
        .to eq(count_deficits: [1, 500, "corrections"], manual_adjustments: [1, nil, "corrections"])
      expect(door.rows(filter: "waste").map(&:value_cents)).to eq([-600])
      expect(door.totals(filter: "corrections")).to eq(cents: -300)
    end

    it "counts a removal as a deficit even when bad data gave it a negative cost, as the Adjustments report does" do
      move(-2, "cycle_count_correction", cost: -150)

      door = described_class.new(date: day)
      report = Inventory::Reports::AdjustmentsService.new(start_date: day, end_date: day,
                                                          types: Inventory::Reports::AdjustmentsService::DEFAULT_TYPES).call

      values = door.figures.to_h { |f| [f.key, f.value] }
      expect(values[:count_shortage]).to eq(report.deficit_cents).and eq(300)
      expect(values[:count_surplus] - values[:count_shortage]).to eq(report.net_cents)
      expect(door.flags.find { |f| f.key == :count_deficits }.cents).to eq(report.deficit_cents)
    end

    it "puts a stock take's correction written after midnight on the take's day" do
      take = StockTake.create!(company: company, user: sara, location: north, status: "completed", business_date: day)
      move(-4, "cycle_count_correction", at: (day + 1).in_time_zone.change(hour: 2), source: take)

      expect(described_class.new(date: day).rows(filter: "corrections").count(:all)).to eq(1)
      expect(described_class.new(date: day + 1).rows(filter: "corrections").count(:all)).to eq(0)
      expect(described_class.new(date: day).rows(filter: "stock_takes")).to eq([take])
    end
  end

  describe DayReview::Doors::Staff do
    let(:owner) { create(:user, :owner, company: company) }
    let(:cash) { Treasury.create!(company: company, name: "Safe", treasury_type: "safe", balance_cents: 0, opening_balance_cents: 0) }

    it "sums staff vouchers, penalties and bonuses of the day and flags shortages charged to staff" do
      Voucher.create!(company: company, direction: "payment", treasury: cash, user: owner, amount_cents: 300_000,
                      voucher_date: day, party: sara)
      Voucher.create!(company: company, direction: "payment", treasury: cash, user: owner, amount_cents: 2_500,
                      voucher_date: day, party: sara, purpose: Voucher::CASH_SHORTAGE)
      Voucher.create!(company: company, direction: "receipt", treasury: cash, user: owner, amount_cents: 1_000,
                      voucher_date: day, party: sara)
      PayrollAdjustment.create!(user: sara, recorded_by: owner, kind: "penalty", unit_type: "fixed", amount_cents: 700,
                                payroll_month: day.beginning_of_month, happened_at: day)
      PayrollAdjustment.create!(user: sara, recorded_by: owner, kind: "bonus", unit_type: "fixed", amount_cents: 400,
                                payroll_month: day.beginning_of_month, happened_at: day)
      absent = create(:attendance_status, company: company, code: "dr_absent", paid_fraction: 0)
      present = create(:attendance_status, company: company, code: "dr_present")
      StaffAttendance.create!(company: company, user: sara, attendance_status: absent, date: day)
      StaffAttendance.create!(company: company, user: owner, attendance_status: present, date: day)

      door = described_class.new(date: day)
      values = door.figures.to_h { |f| [f.key, f.value] }

      expect(values.slice(:paid_to_staff, :received_from_staff, :penalties, :bonuses))
        .to eq(paid_to_staff: 302_500, received_from_staff: 1_000, penalties: 700, bonuses: 400)
      expect(door.flags.to_h { |f| [f.key, [f.count, f.cents, f.filter]] }).to eq(staff_shortages: [1, 2_500, "shortages"])
      expect(door.rows(filter: "attendance").map(&:user)).to eq([sara]) if door.filters.include?("attendance")
    end
  end

  describe DayReview::Doors::Setup do
    let(:owner) { create(:user, :owner, company: company) }

    def during_day(hour = 14, &block)
      travel_to(day.in_time_zone.change(hour: hour), &block)
    end

    it "reads one company's setup changes of the business day and flags the risky ones" do
      item = nil
      owner && sara && till # staff and drawer exist before the day
      during_day do
        Audited.audit_class.as_user(owner) do
          item = create(:menu_item, company: company, name: "Burger", base_price_cents: 8_500)
          item.update!(base_price_cents: 9_500)
          sara.update!(role: "manager")
          create(:category, company: company, name: "Old").destroy!
          Voucher.create!(company: company, direction: "payment", treasury: till, user: owner, amount_cents: 100,
                          voucher_date: day)
        end
      end
      during_day(3) { item.update!(name: "Before the day started") } # 03:00 belongs to the day before
      other = create(:company)
      travel_to(day.in_time_zone.change(hour: 15)) do
        Current.set(company: other) { create(:category, company: other, name: "Not ours") }
      end

      door = described_class.new(date: day)
      values = door.figures.to_h { |f| [f.key, f.value] }
      flags = door.flags.to_h { |f| [f.key, [f.count, f.filter]] }

      expect(values[:people]).to eq(1)
      expect(flags).to include(price_changes: [1, "items"], staff_access_changes: [1, "staff"], records_deleted: [1, "all"])
      types = door.rows(filter: "all").map(&:auditable_type)
      expect(types).to include("MenuItem", "User", "Category")
      expect(types).not_to include("Voucher")
      expect(door.rows(filter: "all").map { |a| a.audited_changes["name"] }).not_to include("Not ours")
      expect(door.rows(filter: "items").map(&:auditable_type).uniq).to eq(["MenuItem"])
    end

    it "leaves out stock level moves but keeps changes to a branch's stock limits" do
      stock = IngredientLocation.create!(ingredient: create(:ingredient, company: company), location: north)
      during_day do
        stock.update!(quantity_on_hand: 5)
        stock.update!(reorder_threshold: 2)
        stock.update!(quantity_on_hand: 3, max_quantity: 9)
      end

      door = described_class.new(date: day)
      expect(door.figures.find { |f| f.key == :changes }.value).to eq(2)
      expect(door.rows(filter: "ingredients").map { |a| a.audited_changes.keys })
        .to contain_exactly(["reorder_threshold"], contain_exactly("quantity_on_hand", "max_quantity"))
    end

    it "files every new audit under its company, even with no current company" do
      category = create(:category, company: company)
      Current.company = nil
      category.update!(name: "Renamed")

      expect(category.audits.last.company_id).to eq(company.id)
    end

    it "audits treasury setup but not balance moves or system ledger treasuries" do
      safe = Treasury.create!(company: company, name: "Safe", treasury_type: "safe", balance_cents: 0, opening_balance_cents: 0)
      expect { safe.update!(balance_cents: 5_000) }.not_to(change { safe.audits.count })
      expect { safe.update!(name: "Main safe") }.to change { safe.audits.count }.by(1)

      ledger = Treasury.create!(company: company, name: "AP", treasury_type: "supplier_ap", balance_cents: 0, opening_balance_cents: 0)
      expect(ledger.audits).to be_empty
    end

    it "never copies the print agent token into the audit trail" do
      setting = CompanySetting.create!(company: company)
      setting.update!(print_agent_token: "secret-token", receipt_footer_text: "Thanks")

      expect(setting.audits.flat_map { |a| a.audited_changes.keys }).to include("receipt_footer_text")
      expect(setting.audits.flat_map { |a| a.audited_changes.keys }).not_to include("print_agent_token")
    end
  end

  describe "sales pipeline doors" do
    let(:company) { create(:company, business_type: "distribution", timezone: "Cairo") }
    let(:owner) { create(:user, :owner, company: company) }
    let(:rep) do
      role = Role.create!(company: company, name: "Rep", key: "rep", permissions: %w[leads:view accounting:reports])
      create(:user, company: company, role: role.key, assigned_role: role, name: "Rami")
    end
    let(:noon) { day.in_time_zone.change(hour: 12) }

    def lead(name, owner_rep: owner, at: noon - 2.days, **attrs)
      @phone = (@phone || 1_000_000_000) + 1
      Lead.create!(company: company, name: name, phone: "0#{@phone}", created_by: owner, assigned_user: owner_rep,
                   created_at: at, **attrs)
    end

    def client(name, owner_rep: owner)
      @phone = (@phone || 1_000_000_000) + 1
      create(:customer, company: company, name: name, phone: "0#{@phone}", assigned_user: owner_rep)
    end

    def contact(subject, at: noon, type: "call")
      attrs = { user: owner, activity_type: type, note: "Spoke", occurred_at: at }
      subject.is_a?(Lead) ? subject.lead_activities.create!(attrs) : CustomerActivity.create!(customer: subject, **attrs)
    end

    def figures(door) = door.figures.to_h { |f| [f.key, f.value] }

    it "counts the calendar day's contacts as the Activities page does, and a rep's own only" do
      shop = client("Shop", owner_rep: rep)
      cafe = client("Cafe")
      prospect = lead("Prospect")
      contact(shop)
      contact(shop, at: day.in_time_zone.change(hour: 1), type: "whatsapp") # after midnight: this calendar day
      contact(cafe, at: (day + 1).in_time_zone.change(hour: 1))             # next calendar day
      contact(cafe, at: noon + 1.hour)
      contact(prospect)
      prospect.change_stage!("contacted", by: owner) # system entry: not a contact

      door = DayReview::Doors::Activities.new(date: day, user: owner)
      expect(figures(door)).to eq(contacts: 4, customers_reached: 2, leads_reached: 1)
      expect(door.rows(filter: "customers", sort: "time", direction: "asc").map(&:customer)).to eq([shop, shop, cafe])
      expect(figures(DayReview::Doors::Activities.new(date: day, user: rep)))
        .to eq(contacts: 2, customers_reached: 1, leads_reached: 0)
    end

    it "lists leads added, moved, converted and lost that day, by branch and by rep" do
      added = lead("Added", at: noon, location: north, owner_rep: rep)
      moved = lead("Moved", location: south)
      won = lead("Won")
      gone = lead("Gone")
      travel_to(noon) do
        moved.change_stage!("qualified", by: owner)
        won.convert!(by: owner)
        gone.mark_lost!(by: owner, lost_reason: "price")
      end
      travel_to(noon + 1.day) { added.change_stage!("contacted", by: owner) }

      door = DayReview::Doors::Leads.new(date: day, user: owner)
      expect(figures(door)).to eq(created: 1, stage_changes: 3, converted: 1, lost: 1)
      expect(door.flags.map { |f| [f.key, f.count, f.filter] }).to eq([[:leads_lost, 1, "lost"]])
      expect(door.rows(filter: "created")).to eq([added])
      expect(door.rows(filter: "stage_changes").map(&:lead)).to contain_exactly(moved, won, gone)
      expect(door.rows(filter: "converted")).to eq([won])
      expect(door.rows(filter: "lost")).to eq([gone])

      expect(figures(DayReview::Doors::Leads.new(date: day, user: owner, location_ids: [south.id])))
        .to eq(created: 0, stage_changes: 1, converted: 0, lost: 0)
      expect(figures(DayReview::Doors::Leads.new(date: day, user: rep)))
        .to eq(created: 1, stage_changes: 0, converted: 0, lost: 0)
    end

    it "shows them to distribution companies only, with leads:view" do
      keys = ->(user, co) { DayReview.doors_for(user, co).map(&:key) & %w[activities leads] }
      expect(keys.call(owner, company)).to eq(%w[activities leads])

      blind = Role.create!(company: company, name: "Blind", key: "blind", permissions: %w[accounting:reports])
      expect(keys.call(create(:user, company: company, role: blind.key, assigned_role: blind), company)).to be_empty

      restaurant = create(:company, business_type: "restaurant")
      expect(keys.call(create(:user, :owner, company: restaurant), restaurant)).to be_empty
    end
  end

  it "puts every flag in one attention group, ranked, and keeps an unknown one" do
    keys = DayReview::FLAG_GROUPS.values.flatten
    expect(keys).to match_array(I18n.t("accounting.day_review.flags", locale: :en).keys)

    flags = %i[over_drawers brand_new price_changes count_deficits].map { |k| DayReview::Door::Flag.new(key: k, count: 1) }
    expect(DayReview.group_flags(flags).transform_values { |list| list.map(&:key) })
      .to eq(money: %i[count_deficits over_drawers], review: %i[price_changes brand_new])
    expect(DayReview.group_flags([])).to be_empty
  end

  it "keeps the doors in the agreed lobby order" do
    expect(DayReview::DOORS.map(&:key)).to eq(%w[sales cash vouchers receivables activities leads payables inventory staff setup])
  end
end
