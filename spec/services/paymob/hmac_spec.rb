# frozen_string_literal: true

require "rails_helper"

RSpec.describe Paymob::Hmac do
  # Paymob's own worked example ("HMAC Transaction Callback" docs).
  let(:obj) do
    {
      "amount_cents" => 100_000, "created_at" => "2024-06-13T11:33:44.592345", "currency" => "EGP",
      "error_occured" => false, "has_parent_transaction" => false, "id" => 192_036_465,
      "integration_id" => 4_097_558, "is_3d_secure" => true, "is_auth" => false, "is_capture" => false,
      "is_refunded" => false, "is_standalone_payment" => true, "is_voided" => false,
      "order" => { "id" => 217_503_754 }, "owner" => 302_852, "pending" => false,
      "source_data" => { "pan" => "2346", "sub_type" => "MasterCard", "type" => "card" }, "success" => true
    }
  end

  it "joins the fields in Paymob's order" do
    joined = described_class::FIELDS.map { |f| described_class.value_at(obj, f) }.join
    expect(joined).to eq("1000002024-06-13T11:33:44.592345EGPfalsefalse1920364654097558truefalsefalsefalsetruefalse217503754302852false2346MasterCardcardtrue")
  end

  it "accepts the right signature and refuses a tampered body, a wrong key or none" do
    hmac = OpenSSL::HMAC.hexdigest("SHA512", "secret", described_class::FIELDS.map { |f| described_class.value_at(obj, f) }.join)

    expect(described_class.valid?(obj, hmac, "secret")).to be(true)
    expect(described_class.valid?(obj.merge("amount_cents" => 1), hmac, "secret")).to be(false)
    expect(described_class.valid?(obj, hmac, "other")).to be(false)
    expect(described_class.valid?(obj, nil, "secret")).to be(false)
  end
end
