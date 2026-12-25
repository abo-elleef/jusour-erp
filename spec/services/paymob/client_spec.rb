# frozen_string_literal: true

require "rails_helper"

RSpec.describe Paymob::Client do
  subject(:client) { described_class.new(account) }

  let(:account) { PaymentGatewayAccount.new(secret_key: "egy_sk_test_x", api_key: "api") }

  def reply(code, body)
    instance_double(HTTParty::Response, code: code, success?: code < 300, parsed_response: body, body: body.to_json)
  end

  it "looks a payment up with the API key's token" do
    allow(HTTParty).to receive(:post).and_return(reply(201, { "token" => "tok" }))
    allow(HTTParty).to receive(:get).and_return(reply(200, { "id" => 5 }))

    expect(client.transaction("5")).to eq("id" => 5)
    expect(HTTParty).to have_received(:get).with("https://accept.paymob.com/api/acceptance/transactions/5",
                                                 hash_including(headers: hash_including("Authorization" => "Bearer tok")))
  end

  it "tells a refusal from no answer" do
    allow(HTTParty).to receive(:post).and_return(reply(400, { "message" => "Full amount already refunded" }))
    expect { client.refund(transaction_id: "5", amount_cents: 100) }.to raise_error(Paymob::Error, /already refunded/) { |e|
      expect(e).not_to be_a(Paymob::NoAnswer)
    }

    allow(HTTParty).to receive(:post).and_return(reply(502, {}))
    expect { client.refund(transaction_id: "5", amount_cents: 100) }.to raise_error(Paymob::NoAnswer)

    allow(HTTParty).to receive(:post).and_raise(Net::ReadTimeout)
    expect { client.refund(transaction_id: "5", amount_cents: 100) }.to raise_error(Paymob::NoAnswer)
  end
end
