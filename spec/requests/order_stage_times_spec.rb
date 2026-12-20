# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Order stage times", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let!(:branch) { create(:location, company: company, name: "Main Branch") }
  let(:cashier) { create(:user, company: company, role: "cashier") }
  let(:cook) { create(:user, company: company, role: "kitchen") }
  let(:owner) { create(:user, :owner, company: company, wages_account_code: 2501) }

  before { Current.company = company }

  def order_for(type: "delivery", status: "submitted", **attrs)
    create(:order, user: cashier, company: company, location: branch, status: status, order_type: type,
                   delivery_address: ("1 Nile St" if type == "delivery"), placed_at: 30.minutes.ago, **attrs)
  end

  it "saves when the kitchen started and finished, and who pressed it" do
    order = order_for(type: "pickup")
    sign_in cook

    patch kitchen_start_path(order)
    expect(order.reload).to have_attributes(status: "in_progress", prep_started_by_id: cook.id)
    expect(order.prep_started_at).to be_within(5.seconds).of(Time.current)

    patch kitchen_ready_path(order)
    expect(order.reload).to have_attributes(status: "ready", ready_by_id: cook.id)
    expect(order.ready_at).to be >= order.prep_started_at
  end

  it "shows only the orders still to cook, each with its status, waiting time and one button" do
    order_for(type: "pickup", notes: "No onions")
    order_for(type: "pickup", status: "in_progress")
    order_for(type: "pickup", status: "ready")
    order_for(type: "pickup", placed_at: 3.days.ago)
    sign_in cook

    %w[en ar].each do |locale|
      get kitchen_path(locale: locale)
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to match(/translation missing/i)
    end
    cards = Nokogiri::HTML(response.body).css("[data-testid=kitchen-order]").group_by { |card| card["data-status"] }
    expect(cards.transform_values { |group| group.map { |card| card.css("form").size } })
      .to eq("submitted" => [1, 1], "in_progress" => [1]) # a ready order has left the screen
    expect(cards["submitted"].map { |card| card.css("[data-controller=elapsed-time]").size }).to eq([0, 1]) # oldest first
    expect(response.body).to include("No onions")
  end

  it "brings a ready order back to the kitchen, marked edited, when its items are changed" do
    order = order_for(type: "pickup", status: "ready", prep_started_at: 20.minutes.ago, ready_at: 5.minutes.ago,
                      ready_by: cook, unlocked_for_edit_at: 1.minute.ago)
    Orders::PlaceService.call(order, user: cashier)
    expect(order.reload).to have_attributes(status: "in_progress", ready_at: nil, ready_by_id: nil)
    expect(order.prep_started_at).to be_present

    sign_in cook
    get kitchen_path
    expect(Nokogiri::HTML(response.body).css("[data-testid=kitchen-order-edited]").size).to eq(1)
  end

  it "tells the kitchen screen when an order it still shows is completed, but not a ready one" do
    cooking = order_for(type: "pickup", status: "in_progress")
    ready = order_for(type: "pickup", status: "ready")
    allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_to)

    Orders::CompleteService.call(ready, user: cashier)
    expect(Turbo::StreamsChannel).not_to have_received(:broadcast_refresh_to)
    Orders::CompleteService.call(cooking, user: cashier)
    expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_to).with("kitchen_#{company.id}").once
  end

  it "gives the kitchen screen a version that changes only when its orders do" do
    order = order_for(type: "pickup")
    sign_in cook
    version = lambda do
      get kitchen_path
      Nokogiri::HTML(response.body).at("[data-kitchen-live-version-value]")["data-kitchen-live-version-value"]
    end

    before = version.call
    expect(version.call).to eq(before)
    order_for(type: "pickup", status: "ready")
    expect(version.call).to eq(before)
    order.start_prep!(by: cook)
    expect(version.call).not_to eq(before)
    Orders::CompleteService.call(order, user: cashier)
    expect(version.call).to eq("") # the empty screen still checks for new orders
    expect(response.body).to include('data-testid="kitchen-sound"')
  end

  it "says so when the kitchen has no orders" do
    sign_in cook
    get kitchen_path(locale: :en)
    expect(response.body).to include(I18n.t("kitchen.empty", locale: :en))
  end

  it "saves who completed the order, not only whose order it is" do
    order = order_for(type: "pickup")
    Orders::CompleteService.call(order, user: cook)
    expect(order.reload).to have_attributes(status: "completed", completed_by_id: cook.id)
    expect(order.completed_at).to be_present
  end

  describe "picked up and delivered" do
    before { sign_in cashier }

    it "marks one after the other and leaves the status alone" do
      order = order_for

      post mark_delivery_pos_order_path(order, stage: "delivered")
      expect(order.reload.delivered_at).to be_nil # not picked up yet

      post mark_delivery_pos_order_path(order, stage: "picked_up")
      expect(order.reload).to have_attributes(status: "submitted", picked_up_by_id: cashier.id, delivered_at: nil)

      post mark_delivery_pos_order_path(order, stage: "delivered")
      expect(order.reload).to have_attributes(status: "submitted", delivered_by_id: cashier.id)
      expect(order.next_delivery_stage).to be_nil
    end

    it "keeps the first time when the button is pressed twice" do
      first = 10.minutes.ago.change(usec: 0)
      order = order_for(picked_up_at: first)
      post mark_delivery_pos_order_path(order, stage: "picked_up")
      expect(order.reload.picked_up_at).to eq(first)
    end

    it "works on an order the cashier already completed" do
      order = order_for(status: "completed")
      post mark_delivery_pos_order_path(order, stage: "picked_up")
      expect(order.reload.picked_up_at).to be_present
    end

    it "refuses pickup, voided and day-old orders, and unknown stages" do
      orders = [order_for(type: "pickup"), order_for(status: "cancelled"), order_for(placed_at: 25.hours.ago)]
      orders.each do |order|
        post mark_delivery_pos_order_path(order, stage: "picked_up")
        expect(order.reload.picked_up_at).to be_nil
      end

      order = order_for
      post mark_delivery_pos_order_path(order, stage: "completed_at")
      expect(order.reload).to have_attributes(status: "submitted", completed_at: nil)
    end

    it "shows the next step on the POS order page" do
      order = order_for
      get pos_order_path(order, from: "shift")
      expect(response.body).to include("order-mark-picked-up")

      order.mark_delivery_stage!("picked_up", by: cashier)
      get pos_order_path(order, from: "shift")
      expect(response.body).to include("order-mark-delivered")
      expect(response.body).not_to include("order-mark-picked-up")
    end

    it "forgets the steps when the order stops being a delivery" do
      order = order_for(picked_up_at: 5.minutes.ago, picked_up_by: cashier)
      order.update!(order_type: "pickup")
      expect(order.reload).to have_attributes(picked_up_at: nil, picked_up_by_id: nil)
    end

    it "keeps the kitchen out" do
      order = order_for
      sign_in cook
      post mark_delivery_pos_order_path(order, stage: "picked_up")
      expect(order.reload.picked_up_at).to be_nil
    end
  end

  it "shows the timeline on the admin order page, with the time between stages" do
    start = Time.current.change(hour: 14)
    order = order_for(status: "ready", placed_at: start, prep_started_at: start + 4.minutes, prep_started_by: cook,
                      ready_at: start + 70.minutes)
    sign_in owner
    get admin_order_path(order, locale: :en)

    page = Nokogiri::HTML(response.body)
    expect(page.css("[data-testid^=order-stage-]").map { |li| li["data-testid"] })
      .to eq(%w[order-stage-placed order-stage-prep-started order-stage-ready])
    expect(page.at("[data-testid=order-stage-prep-started]").text).to include(cook.name, "4")
    expect(order.stage_timeline.map(&:seconds)).to eq([nil, 240.0, 3960.0])
  end

  describe "the report" do
    let!(:kiosk) { create(:location, company: company, name: "Kiosk") }
    let(:today) { Date.current }
    let(:noon) { Time.current.change(hour: 12) }
    let(:range) { { start_date: today - 1, end_date: today } }

    # wait / prep / handover / road in minutes; nil stops the order there.
    def timed(minutes, at: noon, day: today, location: branch, type: "delivery", status: "completed", **attrs)
      times = { placed_at: at }
      minutes.zip(%i[prep_started_at ready_at picked_up_at delivered_at]).each { |m, key| times[key] = (at += m.minutes) }
      order_for(type: type, status: status, location: location, business_date: day, **times, **attrs)
    end

    def service(**opts) = Accounting::StageTimeReportService.new(today - 1, today, **opts)

    before do
      timed([2, 10, 5, 20])
      timed([4, 30, 5, 40])
      timed([6, 11], type: "pickup", location: kiosk)
      timed([], type: "table")                                    # no button pressed
      timed([1, 8], at: noon - 1.day, day: today - 1, type: "pickup")
      timed([90, 90], status: "cancelled")                        # never counted
      timed([90, 90], source: "offline", type: "pickup")          # never counted
    end

    it "averages each stage by day, over the orders where it was marked" do
      rows = service.rows(group: "day")
      expect(rows.map(&:key)).to eq([today - 1, today])
      expect(rows.map(&:orders)).to eq([1, 4])

      figures = rows.last.figures
      expect(figures["prep"]).to have_attributes(average: 17 * 60.0, median: 11 * 60.0, count: 3)
      expect(figures["wait"]).to have_attributes(average: 4 * 60.0, count: 3)
      expect(figures["road"]).to have_attributes(average: 30 * 60.0, count: 2)
      expect(figures["to_delivered"]).to have_attributes(average: 58 * 60.0, count: 2)
    end

    it "averages by branch, and totals over the orders rather than the rows" do
      names = Location.all.index_by(&:id)
      rows = service.rows(group: "branch", sort: "prep", direction: "asc")
      expect(rows.map { |r| names[r.key].name }).to eq(["Kiosk", "Main Branch"])
      expect(rows.last.figures["prep"].average).to eq(16 * 60.0)
      expect(service.totals.figures["prep"]).to have_attributes(average: (10 + 30 + 11 + 8) / 4.0 * 60, count: 4)
      expect(service(order_type: "pickup").totals.orders).to eq(2)
    end

    it "leaves out a stage whose two ends were pressed in the wrong order" do
      order = timed([2, 10])
      order.update_columns(picked_up_at: order.ready_at - 1.minute)
      row = service.order_rows.find { |o| o.id == order.id }
      expect(row["handover_seconds"]).to be_nil
      expect(row["prep_seconds"]).to eq(600.0)
    end

    it "renders every tab, sorted either way, in both languages and as CSV" do
      sign_in owner
      %w[day branch order].product(%w[asc desc], %w[en ar]).each do |tab, dir, locale|
        get admin_accounting_stage_time_reports_path(range.merge(tab: tab, sort: "prep", dir: dir, locale: locale))
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to match(/translation missing/i)
      end

      get admin_accounting_stage_time_reports_path(range.merge(tab: "order", sort: "prep", dir: "desc"))
      expect(Nokogiri::HTML(response.body).css("[data-testid=stage-time-order]").size).to eq(5)

      get admin_accounting_stage_time_reports_path(range.merge(tab: "day", format: :csv))
      last = CSV.parse(response.body).last
      expect(last.first(2)).to eq([today.to_s, "4"])
      expect(last[5..7]).to eq(["17.0", "11.0", "3"])

      get admin_accounting_stage_time_reports_path(range.merge(tab: "order", format: :csv))
      expect(CSV.parse(response.body).size).to eq(6)
    end

    it "drops the delivery columns for other order types and filters by branch" do
      sign_in owner
      get admin_accounting_stage_time_reports_path(range.merge(tab: "branch", order_type: "pickup", location_id: kiosk.id))
      page = Nokogiri::HTML(response.body)
      expect(page.css("[data-testid=stage-time-row]").size).to eq(1)
      expect(page.css("thead th").size).to eq(5) # branch, orders, wait, prep, placed to ready
    end

    it "is closed to a cashier" do
      sign_in cashier
      get admin_accounting_stage_time_reports_path(range)
      expect(response).not_to have_http_status(:ok)
    end
  end
end
