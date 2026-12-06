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

  def order_params(**overrides)
    {
      customer_name: "Dr. Mona", phone: "01012345678", email: "mona@example.com",
      location_id: branch.id, fulfillment: "pickup", payment_choice: "cash", accept_terms: "1",
      items: [{ listing_id: mirror.id, quantity: 2 }, { listing_id: gloves.id, quantity: 1 }],
      website: "", started_at: StorefrontOrders::SubmitService.page_stamp(10.seconds.ago)
    }.merge(overrides)
  end
end
