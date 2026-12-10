# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Notifications", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }

  before do
    Current.company = company
    sign_in owner
  end

  # A superset of interpolation args so any message_key renders cleanly; each
  # template picks only the ones it needs.
  DEFAULT_PARAMS = {
    on_hand: 3, unit: "kg", threshold: 5,
    direction: "up", old_price_cents: 100, new_price_cents: 130, percent: 30.0,
    supplier: "Acme", invoice_number: "VI-1",
    variance_cents: 250, session_date: "2026-08-20"
  }.freeze

  def notify!(type:, key:, name:, created_at: Time.current, read_at: nil)
    Notification.create!(
      recipient: owner, company: company, notification_type: type, read_at: read_at,
      created_at: created_at,
      params: { message_key: key, message_params: DEFAULT_PARAMS.merge(name: name) }
    )
  end

  it "renders for an admin with the filter controls" do
    notify!(type: "inventory", key: "low_stock", name: "Tomatoes")

    get admin_notifications_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(I18n.t("notifications.index.filters.alert_label"))
    expect(response.body).to include(I18n.t("notifications.index.filters.type_label"))
    expect(response.body).to include(I18n.t("notifications.index.filters.from"))
    expect(response.body).to include(I18n.t("notifications.index.filters.to"))
  end

  it "filters by alert (message_key)" do
    notify!(type: "inventory", key: "low_stock", name: "AlphaLow")
    notify!(type: "inventory", key: "price_change", name: "BetaPrice")

    get admin_notifications_path(alert: "price_change")

    expect(response.body).to include("BetaPrice")
    expect(response.body).not_to include("AlphaLow")
  end

  it "filters by type" do
    notify!(type: "inventory", key: "low_stock", name: "InvItem")
    notify!(type: "accounting", key: "cash_variance", name: "AcctItem")

    get admin_notifications_path(type: "accounting")

    expect(response.body).to include("AcctItem")
    expect(response.body).not_to include("InvItem")
  end

  it "filters by a from/to date range on created_at" do
    notify!(type: "inventory", key: "low_stock", name: "OldOne", created_at: 10.days.ago)
    notify!(type: "inventory", key: "low_stock", name: "NewOne", created_at: Time.current)

    get admin_notifications_path(from: 3.days.ago.to_date.to_s, to: Date.current.to_s)

    expect(response.body).to include("NewOne")
    expect(response.body).not_to include("OldOne")
  end

  it "sorts by time ascending when asked" do
    notify!(type: "inventory", key: "low_stock", name: "EarlyItem", created_at: 5.days.ago)
    notify!(type: "inventory", key: "low_stock", name: "LateItem", created_at: 1.day.ago)

    get admin_notifications_path(sort: "time", dir: "asc")

    expect(response.body.index("EarlyItem")).to be < response.body.index("LateItem")
  end

  it "defaults to newest-first" do
    notify!(type: "inventory", key: "low_stock", name: "EarlyItem", created_at: 5.days.ago)
    notify!(type: "inventory", key: "low_stock", name: "LateItem", created_at: 1.day.ago)

    get admin_notifications_path

    expect(response.body.index("LateItem")).to be < response.body.index("EarlyItem")
  end

  it "paginates at 50 per page" do
    60.times { |i| notify!(type: "inventory", key: "low_stock", name: "Item#{i}", created_at: i.hours.ago) }

    get admin_notifications_path
    expect(response.body).to include("Item0")       # newest, page 1
    expect(response.body).not_to include("Item55")  # spills to page 2

    get admin_notifications_path(page: 2)
    expect(response.body).to include("Item55")
  end

  describe "unread by default" do
    it "shows only unread notifications when no status is given" do
      notify!(type: "inventory", key: "low_stock", name: "StillOpen")
      notify!(type: "inventory", key: "low_stock", name: "AlreadyRead", read_at: 1.day.ago)

      get admin_notifications_path

      expect(response.body).to include("StillOpen")
      expect(response.body).not_to include("AlreadyRead")
    end

    it "shows read ones too when the user picks All (blank status)" do
      notify!(type: "inventory", key: "low_stock", name: "StillOpen")
      notify!(type: "inventory", key: "low_stock", name: "AlreadyRead", read_at: 1.day.ago)

      get admin_notifications_path(status: "")

      expect(response.body).to include("StillOpen")
      expect(response.body).to include("AlreadyRead")
    end

    it "offers a link to every notification when nothing is unread" do
      notify!(type: "inventory", key: "low_stock", name: "AlreadyRead", read_at: 1.day.ago)

      get admin_notifications_path

      expect(response.body).to include(admin_notifications_path(status: ""))
    end
  end

  it "links an unread row through open, so following it marks it read" do
    ingredient = create(:ingredient, company: company)
    notification = Notification.create!(
      recipient: owner, company: company, notification_type: "inventory",
      params: { message_key: "low_stock", ingredient_id: ingredient.id,
                message_params: DEFAULT_PARAMS.merge(name: "Tomatoes", ingredient_id: ingredient.id) }
    )

    get admin_notifications_path
    expect(response.body).to include(open_admin_notification_path(notification))
    # A hover prefetch would hit #open and mark it read unseen.
    link = Nokogiri::HTML(response.body).at_css(%(a[href="#{open_admin_notification_path(notification)}"]))
    expect(link["data-turbo-prefetch"]).to eq("false")

    get open_admin_notification_path(notification)
    expect(response).to redirect_to(admin_inventory_ingredient_path(ingredient))
    expect(notification.reload).not_to be_unread
  end

  it "gives other unread rows an Open link through open, e.g. a ticket" do
    notification = Notification.create!(
      recipient: owner, company: company, notification_type: "sales",
      params: { message_key: "ticket_assigned", ticket_id: 55,
                message_params: { ticket_id: 55, ticket_number: "T-55", subject: "Late delivery" } }
    )

    get admin_notifications_path

    expect(response.body).to include(open_admin_notification_path(notification))
  end

  it "keeps the action button on done rows, linking straight to the record" do
    ingredient = create(:ingredient, company: company)
    notification = Notification.create!(
      recipient: owner, company: company, notification_type: "inventory", read_at: 1.hour.ago,
      params: { message_key: "low_stock", ingredient_id: ingredient.id,
                message_params: DEFAULT_PARAMS.merge(name: "Tomatoes", ingredient_id: ingredient.id) }
    )

    get admin_notifications_path(status: "read")

    row = Nokogiri::HTML(response.body).at_css("#notification_#{notification.id}")
    button = row.css("td").last.at_css("a")
    expect(button.text.strip).to eq(I18n.t("notifications.index.view_ingredient"))
    expect(button["href"]).to eq(admin_inventory_ingredient_path(ingredient))
    expect(row.to_html).not_to include(open_admin_notification_path(notification))
  end

  describe "to-do style marking done" do
    it "ticks the row in place with a turbo stream and updates today's progress" do
      done = notify!(type: "inventory", key: "low_stock", name: "First")
      notify!(type: "inventory", key: "low_stock", name: "Second")

      patch mark_read_admin_notification_path(done, view: "unread"),
            headers: { "Accept" => "text/vnd.turbo-stream.html" }

      expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      expect(done.reload).not_to be_unread
      expect(response.body).to include(%(target="notification_#{done.id}"))
      expect(response.body).to include('data-controller="notification-done"')
      expect(response.body).to include('data-notification-done-remove-value="true"')
      expect(response.body).to include(%(target="notifications-progress"))
      expect(response.body).to include(I18n.t("notifications.index.done_today", count: 1))
      expect(response.body).to include(I18n.t("notifications.index.left", count: 1))
    end

    it "keeps the row (ticked) on the All view" do
      done = notify!(type: "inventory", key: "low_stock", name: "First")

      patch mark_read_admin_notification_path(done, view: ""),
            headers: { "Accept" => "text/vnd.turbo-stream.html" }

      expect(response.body).to include('data-notification-done-remove-value="false"')
    end

    it "undoes a done row from its tick: back to unread, and it leaves the Done view" do
      done = notify!(type: "inventory", key: "low_stock", name: "First", read_at: 1.hour.ago)

      get admin_notifications_path(status: "read")
      expect(response.body).to include(mark_unread_admin_notification_path(done, view: "read"))

      patch mark_unread_admin_notification_path(done, view: "read"),
            headers: { "Accept" => "text/vnd.turbo-stream.html" }

      expect(done.reload).to be_unread
      expect(response.body).to include(%(target="notification_#{done.id}"))
      expect(response.body).to include('data-notification-done-remove-value="true"')
      expect(response.body).to include('data-notification-done-undone-value="true"')
      expect(response.body).to include(mark_read_admin_notification_path(done, view: "read"))
      expect(response.body).to include(I18n.t("notifications.index.left", count: 1))
    end

    it "keeps an undone row on the All view" do
      done = notify!(type: "inventory", key: "low_stock", name: "First", read_at: 1.hour.ago)

      patch mark_unread_admin_notification_path(done, view: ""),
            headers: { "Accept" => "text/vnd.turbo-stream.html" }

      expect(done.reload).to be_unread
      expect(response.body).to include('data-notification-done-remove-value="false"')
    end

    it "does not let a user undo someone else's notification" do
      other = create(:user, company: company)
      theirs = Notification.create!(recipient: other, company: company, notification_type: "inventory",
                                    read_at: 1.hour.ago, params: { message_key: "low_stock", message_params: DEFAULT_PARAMS })

      patch mark_unread_admin_notification_path(theirs)

      expect(response).to have_http_status(:not_found)
      expect(theirs.reload).not_to be_unread
    end

    it "shows the all-done state when nothing is left" do
      notify!(type: "inventory", key: "low_stock", name: "Old", read_at: 1.hour.ago)

      get admin_notifications_path

      expect(response.body).to include(I18n.t("notifications.index.all_done_title"))
    end
  end

  it "denies non-admin users" do
    cashier = create(:user, role: "cashier", company: company)
    sign_in cashier

    get admin_notifications_path
    expect(response).to redirect_to(pos_path)
  end

  describe "live notifications" do
    it "subscribes the admin layout to the user's own notification stream" do
      get admin_notifications_path

      expect(response.body).to include('id="notification-popups"')
      expect(response.body).to include('id="notifications-bell-badge"')
      expect(response.body).to include("turbo-cable-stream-source")
    end

    it "opens a notification: marks it read and goes to the invoice it is about" do
      notification = Notification.create!(
        recipient: owner, company: company, notification_type: "sales",
        params: { message_key: "customer_invoice_payment_pending",
                  message_params: { invoice_number: "INV-1", customer_invoice_id: 77 },
                  customer_invoice_id: 77 }
      )

      get open_admin_notification_path(notification)

      expect(response).to redirect_to(admin_sales_customer_invoice_path(77))
      expect(notification.reload).not_to be_unread
    end

    it "opens to the notifications list when there is nothing to link to" do
      notification = notify!(type: "accounting", key: "drawer_variance", name: "x")

      get open_admin_notification_path(notification)

      expect(response).to redirect_to(admin_notifications_path)
    end

    it "cannot open another user's notification" do
      other = create(:user, :owner, company: company)
      notification = Notification.create!(recipient: other, company: company, notification_type: "sales", params: {})

      get open_admin_notification_path(notification)

      expect(response).to have_http_status(:not_found)
      expect(notification.reload).to be_unread
    end

    it "returns the bell count as a turbo stream" do
      notify!(type: "inventory", key: "low_stock", name: "Tomatoes")
      notify!(type: "inventory", key: "low_stock", name: "Onions")

      get badge_admin_notifications_path, headers: { "Accept" => "text/vnd.turbo-stream.html" }

      expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      expect(response.body).to include("notifications-bell-badge")
      expect(response.body).to match(%r{>2</span>})
    end

    it "refreshes the bell in every tab after mark all read" do
      notify!(type: "inventory", key: "low_stock", name: "Tomatoes")

      expect { patch mark_all_read_admin_notifications_path }
        .to have_enqueued_job(Notifications::BroadcastJob).with(owner.id)
    end
  end
end
