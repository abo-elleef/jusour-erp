# frozen_string_literal: true

require "rails_helper"

RSpec.describe CustomerSignIn::VerifyCode do
  include ActiveJob::TestHelper

  let(:company) { create(:company) }
  let(:now) { Time.zone.parse("2026-12-23 12:00") }

  before do
    Current.company = company
    Setting.set("customer_sign_in", true)
  end

  def send_code(phone = "01001234567", at: now)
    CustomerSignIn::RequestCode.call(company: company, phone: phone, now: at)
    CustomerSignIn.unseal(enqueued_jobs.last[:args].last)
  end

  def verify(code, phone: "01001234567", at: now + 1.minute, name: "Mona")
    described_class.call(company: company, phone: phone, code: code, name: name, user_agent: "iPhone", now: at)
  end

  it "creates a verified customer and a remembered device for a new phone" do
    code = send_code
    result = verify(code)

    expect(result).to be_ok
    customer = result.customer
    expect(customer.name).to eq("Mona")
    expect(customer.phone).to eq("01001234567")
    expect(customer.phone_verified_at).to eq(now + 1.minute)
    device = CustomerDevice.find_active(result.token, now: now + 1.minute)
    expect(device.customer).to eq(customer)
    expect(device.phone).to eq("01001234567")
    expect(device.token_digest).not_to eq(result.token)
  end

  it "matches the customer a cashier typed with spaces, without a duplicate" do
    existing = create(:customer, phone: "010 0123 4567", name: "Mona K")
    result = verify(send_code)

    expect(result.customer).to eq(existing)
    expect(Customer.count).to eq(1)
    expect(existing.reload).to be_phone_verified
  end

  it "accepts Arabic digits" do
    code = send_code
    expect(verify(code.tr("0123456789", "٠١٢٣٤٥٦٧٨٩"))).to be_ok
  end

  it "counts wrong codes and locks after five" do
    code = send_code
    wrong = code == "000000" ? "111111" : "000000"
    4.times { |i| expect(verify(wrong).attempts_left).to eq(4 - i) }
    expect(verify(wrong).error).to eq(:expired)
    expect(verify(code).error).to eq(:expired)
  end

  it "refuses an expired or already used code" do
    code = send_code
    expect(verify(code, at: now + 11.minutes).error).to eq(:expired)

    code = send_code(at: now + 12.minutes)
    expect(verify(code, at: now + 13.minutes)).to be_ok
    expect(verify(code, at: now + 13.minutes).error).to eq(:expired)
  end

  it "links the phone's earlier guest requests to the customer" do
    branch = online_branch(company)
    item = create(:menu_item, company: company, base_price_cents: 5_000)
    create(:location_menu_item, location: branch, menu_item: item, available: true)
    guest = OnlineOrders::SubmitService.call(location: branch, params: online_params(item: item, phone: "01001234567")).request
    expect(guest.customer).to be_nil

    result = verify(send_code)
    expect(guest.reload.customer).to eq(result.customer)
    expect(guest).not_to be_verified_phone
  end

  it "marks the order the code was asked for from, and only when its phone matches" do
    branch = online_branch(company)
    item = create(:menu_item, company: company, base_price_cents: 5_000)
    create(:location_menu_item, location: branch, menu_item: item, available: true)
    mine = OnlineOrders::SubmitService.call(location: branch, params: online_params(item: item, phone: "01001234567")).request
    other = OnlineOrders::SubmitService.call(location: branch, params: online_params(item: item, phone: "01111111111")).request

    code = send_code
    described_class.call(company: company, phone: "01001234567", code: code, order_token: other.token, now: now + 1.minute)
    expect(other.reload).not_to be_verified_phone

    code = send_code(at: now + 2.minutes)
    described_class.call(company: company, phone: "01001234567", code: code, order_token: mine.token, now: now + 3.minutes)
    expect(mine.reload).to be_verified_phone
  end
end
