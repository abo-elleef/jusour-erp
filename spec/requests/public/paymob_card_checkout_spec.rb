# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Storefront card checkout (Paymob)", type: :request do
  include_context "storefront orders setup"

  let!(:account) { enable_paymob! }
  let(:slug) { company.slug }
  let(:client) { instance_double(Paymob::Client) }

  before do
    allow(Paymob::Client).to receive(:new).and_return(client)
    allow(client).to receive(:create_intention).and_return("id" => "pi_1", "client_secret" => "cs_1", "intention_order_id" => 99)
    allow(client).to receive(:checkout_url).and_return("https://eg.checkout.paymob.com/?clientSecret=cs_1")
  end

  def signed_callback(obj, secret: HMAC_SECRET)
    hmac = OpenSSL::HMAC.hexdigest("SHA512", secret, Paymob::Hmac::FIELDS.map { |f| Paymob::Hmac.value_at(obj, f) }.join)
    post "#{paymob_webhook_path(company_slug: slug)}?hmac=#{hmac}",
         params: { type: "TRANSACTION", obj: obj }.to_json, headers: { "CONTENT_TYPE" => "application/json" }
  end

  it "offers Card at checkout only while the Paymob account is ready" do
    get public_storefront_basket_path(company_slug: slug)
    expect(response.body).to include('value="card"')

    account.update!(enabled: false)
    get public_storefront_basket_path(company_slug: slug)
    expect(response.body).not_to include('value="card"')
  end

  it "sends the visitor to Paymob with our webhook and tracking page as the callbacks" do
    post public_storefront_orders_path(company_slug: slug), params: order_params(payment_choice: "card")

    expect(response).to have_http_status(:created)
    request = StorefrontOrderRequest.last
    expect(response.parsed_body).to include("url" => "https://eg.checkout.paymob.com/?clientSecret=cs_1",
                                            "tracking_url" => public_storefront_order_path(company_slug: slug, token: request.token))
    expect(client).to have_received(:create_intention).with(hash_including(
      notification_url: "http://www.example.com/webhooks/paymob/#{slug}",
      redirection_url: "http://www.example.com/s/#{slug}/orders/#{request.token}"
    ))
  end

  describe "webhook" do
    let(:request_record) do
      StorefrontOrders::SubmitService.call(storefront: storefront, params: order_params(payment_choice: "card")).request.tap do |r|
        r.update!(payment_attempts: 1)
      end
    end

    it "confirms the order on a correctly signed success" do
      signed_callback(paymob_transaction(request_record))

      expect(response).to have_http_status(:ok)
      expect(request_record.reload).to be_converted
      expect(request_record.customer_invoice).to be_confirmed
    end

    it "refuses a bad signature and changes nothing" do
      signed_callback(paymob_transaction(request_record), secret: "forged")

      expect(response).to have_http_status(:unauthorized)
      expect(request_record.reload).to be_awaiting_payment
    end

    it "answers 200 to an order it doesn't know, so Paymob stops retrying" do
      obj = paymob_transaction(request_record).deep_merge("order" => { "merchant_order_id" => "nope.1" })
      signed_callback(obj)
      expect(response).to have_http_status(:ok)
    end
  end

  describe "tracking page" do
    let(:order) { StorefrontOrders::SubmitService.call(storefront: storefront, params: order_params(payment_choice: "card")).request }

    it "offers to pay, and asks Paymob (refreshing) when the visitor comes back from it" do
      get public_storefront_order_path(company_slug: slug, token: order.token)
      expect(response.body).to include(public_storefront_order_pay_path(company_slug: slug, token: order.token))

      order.update!(payment_attempts: 1)
      expect do
        get public_storefront_order_path(company_slug: slug, token: order.token, id: "123", success: "true")
      end.to have_enqueued_job(StorefrontOrders::InquireJob)
      expect(response.body).to include("auto-refresh")
      expect(response.body).not_to include(public_storefront_order_pay_path(company_slug: slug, token: order.token))
    end

    it "pays again after a declined card" do
      order.update!(status: "payment_failed", payment_attempts: 1)
      post public_storefront_order_pay_path(company_slug: slug, token: order.token)

      expect(response).to redirect_to("https://eg.checkout.paymob.com/?clientSecret=cs_1")
      expect(order.reload).to have_attributes(status: "awaiting_payment", payment_attempts: 2)
    end
  end
end
