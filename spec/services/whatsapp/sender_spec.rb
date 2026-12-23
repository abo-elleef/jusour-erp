# frozen_string_literal: true

require "rails_helper"

RSpec.describe Whatsapp::Sender do
  let(:company) { create(:company, name: "SAQR") }

  before { Current.company = company }

  def shared_env!
    stub_const("ENV", ENV.to_h.merge("WHATSAPP_PHONE_NUMBER_ID" => "999", "WHATSAPP_ACCESS_TOKEN" => "shared-token"))
  end

  it "uses the company's own ready account first" do
    shared_env!
    WhatsappAccount.create!(enabled: true, phone_number_id: "111", access_token: "own-token", display_name: "SAQR")

    sender = described_class.for(company)
    expect(sender.kind).to eq(:own)
    expect(sender.display_name).to eq("SAQR")
  end

  it "falls back to Jusour's shared number when the own account is off" do
    shared_env!
    WhatsappAccount.create!(enabled: false, phone_number_id: "111", access_token: "own-token")

    sender = described_class.for(company)
    expect(sender.kind).to eq(:shared)
    expect(sender.display_name).to eq("Jusour")
  end

  it "uses the log sender in development and test when neither exists" do
    expect(described_class.for(company).kind).to eq(:fake)
  end

  it "has no sender in production when neither exists" do
    allow(Rails.env).to receive(:local?).and_return(false)
    expect(described_class.for(company)).to be_nil
  end

  it "keeps the access token encrypted at rest" do
    account = WhatsappAccount.create!(enabled: true, phone_number_id: "111", access_token: "own-token")
    raw = WhatsappAccount.connection.select_value("SELECT access_token FROM whatsapp_accounts WHERE id = '#{account.id}'")
    expect(raw).not_to include("own-token")
  end

  describe Whatsapp::CloudApi do
    it "builds Meta's authentication template with the code in the body and the copy button" do
      body = described_class.auth_code_body(phone: "01001234567", code: "482913", locale: "ar", template: "customer_login_code")

      expect(body[:to]).to eq("201001234567")
      expect(body[:template][:name]).to eq("customer_login_code")
      expect(body[:template][:language]).to eq({ code: "ar" })
      expect(body[:template][:components]).to eq([
        { type: "body", parameters: [{ type: "text", text: "482913" }] },
        { type: "button", sub_type: "url", index: "0", parameters: [{ type: "text", text: "482913" }] }
      ])
    end

    it "posts with the sender's token and returns Meta's message id" do
      response = instance_double(HTTParty::Response, success?: true, code: 200,
                                                     parsed_response: { "messages" => [{ "id" => "wamid.1" }] })
      expect(HTTParty).to receive(:post) do |url, options|
        expect(url).to eq("https://graph.facebook.com/#{described_class.graph_version}/111/messages")
        expect(options[:headers]["Authorization"]).to eq("Bearer own-token")
        response
      end

      client = described_class.new(phone_number_id: "111", access_token: "own-token", template: "customer_login_code")
      expect(client.send_auth_code(phone: "01001234567", code: "482913", locale: "en")).to eq("wamid.1")
    end

    it "raises a readable error when Meta refuses" do
      response = instance_double(HTTParty::Response, success?: false, code: 400, body: "",
                                                     parsed_response: { "error" => { "code" => 132_001, "message" => "Template does not exist" } })
      allow(HTTParty).to receive(:post).and_return(response)

      client = described_class.new(phone_number_id: "111", access_token: "t", template: "x")
      expect { client.send_auth_code(phone: "01001234567", code: "1", locale: "ar") }
        .to raise_error(Whatsapp::Error, /132001 Template does not exist/)
    end
  end
end
