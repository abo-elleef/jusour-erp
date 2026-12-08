# frozen_string_literal: true

# A distribution company whose storefront takes orders: one branch with a
# delivery area served by a courier, two priced products, an InstaPay method
# that wants a proof photo, and a web rep. Used by the storefront-order specs.
RSpec.shared_context "storefront orders setup" do
  let(:company) { create(:company, business_type: "distribution", slug: "acme-dental", name: "Acme Dental") }

  # Before the let! blocks, so their records are built inside this tenant.
  # Distribution companies have the storefront and credit sales on by default.
  before { Current.company = company }

  let!(:owner) { create(:user, :owner, company: company) }
  let!(:web_rep) { create(:user, company: company, name: "Web Rep") }
  let!(:branch) { create(:location, company: company, name: "Nasr City", storefront_orders_enabled: true) }
  let!(:courier) { create(:shipping_company, company: company, name: "Bosta") }
  let!(:area) { DeliveryArea.create!(company: company, location: branch, name: "Heliopolis", fee_cents: 5_000, shipping_company: courier) }
  let!(:storefront) do
    Storefront.create!(company: company, enabled: true, orders_enabled: true, web_rep_user: web_rep, subdomain: "acme")
  end
  let(:category) { create(:ingredient_category, company: company) }
  let!(:mirror) do
    item = create(:ingredient, company: company, ingredient_category: category, name: "Mouth mirror", selling_price_cents: 4_500)
    StorefrontListing.create!(company: company, ingredient: item)
  end
  let!(:gloves) do
    item = create(:ingredient, company: company, ingredient_category: category, name: "Nitrile gloves", selling_price_cents: 9_900)
    StorefrontListing.create!(company: company, ingredient: item)
  end
  let!(:wallet) do
    Treasury.create!(company: company, name: "InstaPay", treasury_type: "mobile_wallet", balance_cents: 0, opening_balance_cents: 0)
  end
  let!(:instapay) do
    Sales::PaymentMethod.create!(company: company, name: "InstaPay", treasury: wallet, requires_proof_image: true,
                                 storefront_enabled: true, instructions: "Send to acme@instapay")
  end

  def proof_upload
    Rack::Test::UploadedFile.new(Rails.root.join("spec/fixtures/files/storefront_product.png"), "image/png")
  end

  HMAC_SECRET = "test-hmac-secret"

  # The company's Paymob account, ready for card payments, with a "Paymob"
  # treasury behind its card method.
  def enable_paymob!
    account = PaymentGatewayAccount.new(provider: "paymob", company: company)
    Paymob::AccountSetup.call(account: account, params: {
      enabled: true, mode: "test", card_integration_id: "4097558",
      secret_key: "egy_sk_test_abc", public_key: "egy_pk_test_abc", api_key: "api-key", hmac_secret: HMAC_SECRET
    }) || raise(account.errors.full_messages.to_sentence)
    account
  end

  # A transaction object as Paymob sends it in a callback or an inquiry.
  def paymob_transaction(request, success: true, amount_cents: request.total_cents, id: 192_036_465, **extra)
    {
      "id" => id, "pending" => false, "amount_cents" => amount_cents, "success" => success,
      "is_auth" => false, "is_capture" => false, "is_standalone_payment" => true, "is_voided" => false,
      "is_refunded" => false, "is_3d_secure" => true, "integration_id" => 4_097_558, "has_parent_transaction" => false,
      "created_at" => "2026-12-08T11:33:44.592345", "currency" => "EGP", "error_occured" => false, "owner" => 302_852,
      "order" => { "id" => 217_503_754, "merchant_order_id" => request.paymob_reference },
      "source_data" => { "pan" => "2346", "sub_type" => "MasterCard", "type" => "card" },
      "data" => { "message" => success ? "Approved" : "Declined" }
    }.merge(extra)
  end

  def order_params(**overrides)
    {
      customer_name: "Dr. Mona", phone: "01012345678", email: "mona@example.com",
      location_id: branch.id, fulfillment: "pickup", payment_choice: "cash", accept_terms: "1",
      items: [{ listing_id: mirror.id, quantity: 2 }, { listing_id: gloves.id, quantity: 1 }],
      website: "", started_at: StorefrontOrders::SubmitService.page_stamp(10.seconds.ago)
    }.merge(overrides)
  end
end
