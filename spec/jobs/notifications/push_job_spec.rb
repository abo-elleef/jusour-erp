# frozen_string_literal: true

require "rails_helper"

RSpec.describe Notifications::PushJob, type: :job do
  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:sent) { [] }

  before do
    Current.company = company
    allow(PushSubscription).to receive(:configured?).and_return(true)
    allow(PushSubscription).to receive(:vapid).and_return({ subject: "mailto:t@example.test", public_key: "pub", private_key: "priv" })
    allow(WebPush).to receive(:payload_send) { |**args| sent << args }
  end

  def device!(user = owner, endpoint: "https://fcm.googleapis.com/fcm/send/#{SecureRandom.hex(4)}", locale: "en")
    PushSubscription.register!(user: user, endpoint: endpoint, p256dh: "p", auth: "a", locale: locale)
  end

  def notify!(message_key: "customer_invoice_payment_pending", read_at: nil)
    Notification.create!(
      recipient: owner, company: company, notification_type: "sales", read_at: read_at,
      params: { message_key: message_key,
                message_params: { invoice_number: "INV-7", customer_invoice_id: 42, name: "Flour",
                                  on_hand: 1, unit: "kg", threshold: 5, count: 3, out_of_stock: 1 },
                customer_invoice_id: 42 }
    )
  end

  describe "queueing" do
    it "is queued for a new notification when the recipient has a device" do
      device!
      expect { notify! }.to have_enqueued_job(described_class)
    end

    it "is not queued for someone with no device" do
      expect { notify! }.not_to have_enqueued_job(described_class)
    end

    it "is not queued again when the notification is marked read" do
      device!
      notification = notify!
      expect { notification.mark_as_read! }.not_to have_enqueued_job(described_class)
    end
  end

  it "sends the notification to every device of the recipient" do
    device!
    device!
    notification = notify!

    described_class.perform_now(notification.id)

    expect(sent.size).to eq(2)
    payload = JSON.parse(sent.first[:message])
    expect(payload).to include(
      "url" => "/admin/notifications/#{notification.id}/open",
      "tag" => "notification-#{notification.id}",
      "level" => "alert",
      "dir" => "ltr"
    )
    expect(payload["title"]).to be_present
    expect(payload["icon"]).to eq("/icons/icon-192.png")
    expect(payload["body"]).to include("INV-7")
    expect(sent.first).to include(urgency: "high", ttl: 24.hours.to_i, p256dh: "p", auth: "a")
  end

  it "writes the text in the language the device chose" do
    device!(locale: "ar")
    notification = notify!

    described_class.perform_now(notification.id)

    payload = JSON.parse(sent.first[:message])
    expect(payload).to include("lang" => "ar", "dir" => "rtl")
    expect(payload["title"]).to eq(I18n.with_locale(:ar) { I18n.t("notifications.keys.customer_invoice_payment_pending") })
  end

  it "does not push quiet kinds" do
    device!
    notification = notify!(message_key: "low_stock")

    described_class.perform_now(notification.id)

    expect(sent).to be_empty
  end

  it "sends popup kinds at normal urgency" do
    device!
    notification = notify!(message_key: "low_stock_digest")

    described_class.perform_now(notification.id)

    expect(sent.first[:urgency]).to eq("normal")
  end

  it "does not push a notification already read" do
    device!
    notification = notify!(read_at: Time.current)

    described_class.perform_now(notification.id)

    expect(sent).to be_empty
  end

  it "does not push to an inactive user" do
    device!
    notification = notify!
    owner.update_columns(active: false)

    described_class.perform_now(notification.id)

    expect(sent).to be_empty
  end

  it "does nothing while push is not configured" do
    device!
    notification = notify!
    allow(PushSubscription).to receive(:configured?).and_return(false)

    described_class.perform_now(notification.id)

    expect(sent).to be_empty
  end

  it "removes a device the push service says is gone and still reaches the others" do
    gone = device!
    kept = device!
    notification = notify!
    response = instance_double(Net::HTTPResponse, body: "gone")
    allow(WebPush).to receive(:payload_send) do |**args|
      raise WebPush::ExpiredSubscription.new(response, "fcm.googleapis.com") if args[:endpoint] == gone.endpoint

      sent << args
    end

    described_class.perform_now(notification.id)

    expect(PushSubscription.exists?(gone.id)).to be(false)
    expect(sent.map { |a| a[:endpoint] }).to eq([kept.endpoint])
  end

  it "keeps a device after a passing failure and does not raise" do
    device = device!
    notification = notify!
    allow(WebPush).to receive(:payload_send).and_raise(Net::OpenTimeout)

    expect { described_class.perform_now(notification.id) }.not_to raise_error
    expect(PushSubscription.exists?(device.id)).to be(true)
  end
end
