# frozen_string_literal: true

require "rails_helper"

RSpec.describe CustomerSignIn::RequestCode do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:company) { create(:company) }
  let(:now) { Time.zone.parse("2026-12-23 12:00") }

  before do
    Current.company = company
    Setting.set("customer_sign_in", true)
  end

  def request_code(phone = "0100 123 4567", **opts)
    described_class.call(company: company, phone: phone, ip: "1.2.3.4", now: now, **opts)
  end

  it "stores only a digest and queues the send with the code sealed" do
    result = nil
    expect { result = request_code }.to have_enqueued_job(CustomerSignIn::SendCodeJob)

    expect(result).to be_ok
    expect(result.phone).to eq("01001234567")
    row = CustomerPhoneCode.last
    expect(row.sender).to eq("fake")
    expect(row.expires_at).to eq(now + 10.minutes)
    sealed = enqueued_jobs.last[:args].last
    code = CustomerSignIn.unseal(sealed)
    expect(code).to match(/\A\d{6}\z/)
    expect(sealed).not_to include(code)
    expect(row.code_digest).to eq(CustomerPhoneCode.digest(code))
  end

  it "is unavailable while the company's switch is off" do
    Setting.set("customer_sign_in", false)
    expect(request_code.error).to eq(:unavailable)
    expect(CustomerPhoneCode.count).to eq(0)
  end

  it "refuses a number that isn't an Egyptian mobile" do
    expect(request_code("12345").error).to eq(:invalid_phone)
  end

  it "waits a minute between codes for one phone" do
    request_code
    result = described_class.call(company: company, phone: "01001234567", now: now + 20.seconds)
    expect(result.error).to eq(:too_soon)
    expect(result.retry_in).to eq(40)
    expect(described_class.call(company: company, phone: "01001234567", now: now + 61.seconds)).to be_ok
  end

  it "stops at five codes a day for one phone" do
    5.times { |i| described_class.call(company: company, phone: "01001234567", now: now + (i * 2).minutes) }
    expect(described_class.call(company: company, phone: "01001234567", now: now + 20.minutes).error).to eq(:too_many)
  end

  it "stops at ten codes an hour from one address" do
    10.times { |i| described_class.call(company: company, phone: "0100123456#{i}", ip: "9.9.9.9", now: now) }
    expect(described_class.call(company: company, phone: "01111111111", ip: "9.9.9.9", now: now).error).to eq(:too_many)
  end

  it "stops at the company's daily ceiling" do
    stub_const("#{described_class}::MAX_PER_COMPANY_PER_DAY", 2)
    request_code("01000000001")
    request_code("01000000002")
    expect(request_code("01000000003").error).to eq(:busy)
  end

  it "caps the shared Jusour number per company and month" do
    stub_const("#{described_class}::MAX_SHARED_PER_MONTH", 1)
    env = { "WHATSAPP_PHONE_NUMBER_ID" => "123", "WHATSAPP_ACCESS_TOKEN" => "token" }
    stub_const("ENV", ENV.to_h.merge(env))
    expect(request_code("01000000001")).to be_ok
    expect(CustomerPhoneCode.last.sender).to eq("shared")
    expect(request_code("01000000002").error).to eq(:busy)
  end

  it "answers a blocked customer like anyone else but sends nothing" do
    create(:customer, phone: "01001234567", blocked_at: now)
    result = nil
    expect { result = request_code }.not_to have_enqueued_job(CustomerSignIn::SendCodeJob)
    expect(result).to be_ok
    expect(CustomerPhoneCode.count).to eq(0)
  end
end
