# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Sales::Bundles", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let!(:tray) { create(:ingredient, company: company, ingredient_category: category, name: "Tray", unit: "kg", selling_price_cents: 12_000) }
  let!(:kit) { create(:ingredient, company: company, ingredient_category: category, name: "Kit", unit: "kg", selling_price_cents: 30_000) }
  let(:customer) { create(:customer, company: company, name: "Clinic", customer_type: "commercial") }

  before do
    Current.company = company
    sign_in owner
  end

  def items_attrs
    { "0" => { ingredient_id: tray.id, quantity: "2" }, "1" => { ingredient_id: kit.id, quantity: "1" } }
  end

  it "creates, lists, shows, edits and deletes a bundle" do
    get new_admin_sales_bundle_path
    expect(response).to have_http_status(:ok)

    post admin_sales_bundles_path, params: { bundle: { name: "Starter", price_pounds: "500", active: "1", bundle_items_attributes: items_attrs } }
    bundle = Bundle.last
    expect(response).to redirect_to(admin_sales_bundle_path(bundle))
    expect(bundle.price_cents).to eq(50_000)
    expect(bundle.bundle_items.map(&:quantity)).to eq([2, 1])

    get admin_sales_bundles_path(availability: "available", q: "Start")
    expect(response.body).to include("Starter")
    get admin_sales_bundle_path(bundle)
    expect(response.body).to include("Tray")
    get edit_admin_sales_bundle_path(bundle)
    expect(response).to have_http_status(:ok)

    patch admin_sales_bundle_path(bundle), params: { bundle: { price_pounds: "450" } }
    expect(bundle.reload.price_cents).to eq(45_000)

    delete admin_sales_bundle_path(bundle)
    expect(Bundle.exists?(bundle.id)).to be(false)
  end

  it "publishes a bundle to the website with photos, and removes a photo" do
    photo = Rack::Test::UploadedFile.new(Rails.root.join("spec/fixtures/files/storefront_product.png"), "image/png")
    get new_admin_sales_bundle_path
    expect(response.body).to include("bundle[storefront_published]")

    post admin_sales_bundles_path, params: { bundle: { name: "Web Starter", price_pounds: "500", active: "1",
                                                       storefront_published: "1", description_ar: "باقة البداية",
                                                       images: [photo], bundle_items_attributes: items_attrs } }
    bundle = Bundle.last
    expect(bundle).to have_attributes(storefront_published: true, slug: "web-starter", description_ar: "باقة البداية")
    expect(bundle.images.count).to eq(1)

    patch admin_sales_bundle_path(bundle), params: { bundle: { images: [photo] } }
    expect(bundle.reload.images.count).to eq(2)

    delete remove_image_admin_sales_bundle_path(bundle, attachment_id: bundle.images.first.id)
    expect(bundle.reload.images.count).to eq(1)
  end

  it "shows the website status on the bundle page, with a link only while it is live" do
    Storefront.create!(company: company, enabled: true, subdomain: "bundle-co")
    bundle = Bundle.create!(name: "Web Set", price_cents: 50_000, bundle_items_attributes: items_attrs.values)
    public_path = public_storefront_bundle_path(company_slug: company.slug, bundle_slug: "web-set")

    get admin_sales_bundle_path(bundle)
    expect(response.body).to include(I18n.t("sales.bundles.show.website.not_listed", locale: :ar))
    expect(response.body).not_to include(public_path)

    bundle.update!(storefront_published: true)
    get admin_sales_bundle_path(bundle)
    expect(response.body).to include(I18n.t("sales.bundles.show.website.live", locale: :ar), public_path)

    bundle.update!(active: false)
    get admin_sales_bundle_path(bundle)
    expect(response.body).to include(I18n.t("sales.bundles.show.website.hidden", locale: :ar))
    expect(response.body).not_to include(public_path)
  end

  it "re-renders the form with errors" do
    post admin_sales_bundles_path, params: { bundle: { name: "", price_pounds: "1", bundle_items_attributes: { "0" => { ingredient_id: tray.id, quantity: "1" } } } }
    expect(response).to have_http_status(:unprocessable_entity)
  end

  it "is closed to roles without sales:manage_bundles" do
    role = Role.create!(company: company, name: "Rep", key: "rep", permissions: %w[customers:manage])
    rep = create(:user, company: company, role: "custom", role_id: role.id)
    sign_in rep
    get admin_sales_bundles_path
    expect(response).to redirect_to(admin_root_path)
  end

  describe "on the invoice" do
    let!(:bundle) { Bundle.create!(name: "Starter", price_cents: 50_000, bundle_items_attributes: items_attrs.values) }

    it "saves a bundle from the invoice form, ignoring any price sent, and shows it grouped" do
      get new_admin_sales_customer_invoice_path
      expect(response.body).to include("Starter")

      post admin_sales_customer_invoices_path, params: {
        commit_action: "draft",
        customer_invoice: { customer_id: customer.id, location_id: location.id, invoice_date: Date.current,
          customer_invoice_bundles_attributes: { "0" => { bundle_id: bundle.id, quantity: "2", unit_price_cents: "1" } } }
      }
      inv = CustomerInvoice.last
      expect(inv.total_cents).to eq(100_000)
      expect(inv.customer_invoice_lines.map { |l| [l.ingredient, l.quantity.to_i] }).to eq([[tray, 4], [kit, 2]])

      get admin_sales_customer_invoice_path(inv)
      expect(response.body).to include("Starter")
      get edit_admin_sales_customer_invoice_path(inv)
      expect(response.body).to include("Starter")
      expect(response.body).not_to include("customer_invoice[customer_invoice_lines_attributes][0][ingredient_id]\" value=\"#{tray.id}")
    end
  end
end
