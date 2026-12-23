# frozen_string_literal: true

require "rails_helper"

RSpec.describe CustomerSignIn::SendCodeJob do
  let(:company) { create(:company) }

  before { Current.company = company }

  def code_row(**attrs)
    CustomerPhoneCode.create!(phone: "01001234567", code_digest: CustomerPhoneCode.digest("482913"),
                              expires_at: 10.minutes.from_now, sender: "own", locale: "ar", **attrs)
  end

  it "sends the code through the company's sender and records Meta's id" do
    WhatsappAccount.create!(enabled: true, phone_number_id: "1", access_token: "t")
    client = instance_double(Whatsapp::CloudApi)
    allow(Whatsapp::CloudApi).to receive(:new).and_return(client)
    expect(client).to receive(:send_auth_code).with(phone: "01001234567", code: "482913", locale: "ar").and_return("wamid.9")

    row = code_row
    described_class.perform_now(row.id, CustomerSignIn.seal("482913"))
    expect(row.reload.whatsapp_message_id).to eq("wamid.9")
    expect(row.sent_at).to be_present
  end

  it "keeps a failure on the row without retrying" do
    WhatsappAccount.create!(enabled: true, phone_number_id: "1", access_token: "t")
    client = instance_double(Whatsapp::CloudApi)
    allow(Whatsapp::CloudApi).to receive(:new).and_return(client)
    allow(client).to receive(:send_auth_code).and_raise(Whatsapp::Error, "131047 Re-engagement")

    row = code_row
    expect { described_class.perform_now(row.id, CustomerSignIn.seal("482913")) }.not_to raise_error
    expect(row.reload.send_error).to include("131047")
    expect(row.sent_at).to be_nil
  end

  it "does nothing for a code already used" do
    row = code_row(consumed_at: Time.current)
    expect(Whatsapp::Sender).not_to receive(:for)
    described_class.perform_now(row.id, CustomerSignIn.seal("482913"))
  end
end
