# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Customer invoice paid by several methods", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:role) { Role.create!(company: company, name: "Rep", key: "custom", permissions: ["customers:manage"]) }
  let(:rep) { create(:user, company: company, role: "custom", role_id: role.id) }
  let(:saif) { create(:user, company: company, role: "custom", role_id: role.id) }
  let(:nagar) { create(:user, company: company, role: "custom", role_id: role.id) }
  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let!(:ingredient) { create(:ingredient, company: company, ingredient_category: category, name: "Kit", unit: "kg") }
  let(:customer) { create(:customer, company: company, name: "Clinic", customer_type: "commercial", assigned_user: rep) }
  let(:bank) { Treasury.create!(name: "Bank", treasury_type: "bank", balance_cents: 0, opening_balance_cents: 0, company: company) }
  let!(:drawer) { Treasury.create!(name: "Drawer", treasury_type: "cash_drawer", balance_cents: 0, opening_balance_cents: 0, company: company) }
  let!(:instapay) { create(:sales_payment_method, company: company, treasury: bank, name: "InstaPay") }
  let!(:vodafone) { create(:sales_payment_method, company: company, treasury: bank, name: "Vodafone") }

  before do
    Current.company = company
    instapay.approvers << saif
    vodafone.approvers << nagar
  end

  def create_split(payments, commit: "confirm")
    sign_in rep
    post admin_sales_customer_invoices_path, params: { commit_action: commit, customer_invoice: {
      customer_id: customer.id, location_id: location.id, invoice_date: Date.current, payment_method: "split", fulfillment_method: "pickup",
      customer_invoice_lines_attributes: { "0" => { ingredient_id: ingredient.id, quantity: "5", unit: "kg", unit_price_pounds: "20" } },
      invoice_payments_attributes: payments.each_with_index.to_h { |(choice, amount), i| [i.to_s, { method_choice: choice, amount_pounds: amount }] }
    } }
    Current.company = company
    CustomerInvoice.order(:created_at).last
  end

  def act(user, path, **params)
    sign_in user
    post path, params: params
    Current.company = company
  end

  def pay(inv, method) = inv.invoice_payments.find_by(sales_payment_method_id: method.id)

  it "runs from the form to confirmed, each approver seeing and approving only their own" do
    inv = create_split([[instapay.id, "60"], [vodafone.id, "30"], ["cash", "10"]])
    expect(inv.status).to eq("pending_payment_confirmation")

    sign_in saif
    get admin_sales_customer_invoice_path(inv)
    page = Nokogiri::HTML(response.body)
    expect(page.css('[data-testid="invoice-payments"] tbody tr').size).to eq(3)
    actions = page.css('[data-testid="invoice-payments"] form').map { |f| f["action"] }
    expect(actions).to contain_exactly(a_string_including("approve_payment", pay(inv, instapay).id),
                                       a_string_including("reject_payment", pay(inv, instapay).id))

    act(saif, approve_payment_admin_sales_customer_invoice_path(inv), payment_id: pay(inv, vodafone).id)
    expect(pay(inv, vodafone).status).to eq("pending")
    act(saif, approve_payment_admin_sales_customer_invoice_path(inv), payment_id: pay(inv, instapay).id)
    expect([pay(inv, instapay).status, inv.reload.status]).to eq(%w[received pending_payment_confirmation])
    expect(Sales::OwnershipScope.for(saif).invoices).not_to include(inv)
    expect(Sales::OwnershipScope.for(nagar).invoices).to include(inv)

    act(nagar, approve_payment_admin_sales_customer_invoice_path(inv), payment_id: pay(inv, vodafone).id)
    expect(inv.reload.status).to eq("confirmed")

    sign_in owner
    %w[details timeline].each do |tab|
      get admin_sales_customer_invoice_path(inv, tab: tab)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("InstaPay", "Vodafone")
    end
    get print_admin_sales_customer_invoice_path(inv, size: "a4")
    expect(response.body).to include("InstaPay")
    get admin_sales_customer_invoices_path
    expect(response).to have_http_status(:ok)
  end

  it "takes a waiting invoice back to draft and edits it with the received payment locked" do
    inv = create_split([[instapay.id, "60"], ["cash", "40"]])
    act(rep, withdraw_payments_admin_sales_customer_invoice_path(inv))
    expect(inv.reload.status).to eq("draft")

    get edit_admin_sales_customer_invoice_path(inv)
    page = Nokogiri::HTML(response.body)
    fieldset = page.at_css('fieldset[data-controller="invoice-payments"]')
    expect(fieldset["disabled"]).to be_nil
    expect(fieldset["data-invoice-payments-received-value"]).to eq("4000")
    expect(fieldset.css('[data-invoice-payments-target="list"] [data-invoice-payments-target="row"]').size).to eq(1)

    get admin_sales_customer_invoice_path(inv, tab: "timeline")
    expect(response.body).to include(I18n.t("sales.customer_invoices.timeline.kinds.payments_withdrawn"))
    expect(response.body).not_to include(I18n.t("sales.customer_invoices.timeline.kinds.payment_rejected"))
  end

  it "names a rejection as one" do
    inv = create_split([[instapay.id, "60"], ["cash", "40"]])
    act(saif, reject_payment_admin_sales_customer_invoice_path(inv), payment_id: pay(inv, instapay).id)
    expect([inv.reload.status, pay(inv, instapay).status]).to eq(%w[draft rejected])
    sign_in rep
    get admin_sales_customer_invoice_path(inv, tab: "timeline")
    expect(response.body).to include(I18n.t("sales.customer_invoices.timeline.kinds.payment_rejected"))
  end

  it "shows the form again with the typed payments when one is wrong" do
    sign_in rep
    create_split([[instapay.id, "0"], ["cash", "100"]])
    expect(response).to have_http_status(:unprocessable_entity)
    expect(Nokogiri::HTML(response.body).css('[data-invoice-payments-target="list"] [data-invoice-payments-target="row"]').size).to eq(2)
  end

  it "doesn't approve a single online payment by confirming a second time" do
    sign_in rep
    post admin_sales_customer_invoices_path, params: { commit_action: "confirm", customer_invoice: {
      customer_id: customer.id, location_id: location.id, invoice_date: Date.current, payment_method: "online",
      sales_payment_method_id: instapay.id, fulfillment_method: "pickup",
      customer_invoice_lines_attributes: { "0" => { ingredient_id: ingredient.id, quantity: "5", unit: "kg", unit_price_pounds: "20" } }
    } }
    Current.company = company
    inv = CustomerInvoice.last
    expect(inv.status).to eq("pending_payment_confirmation")

    act(rep, confirm_admin_sales_customer_invoice_path(inv))
    expect(inv.reload.status).to eq("pending_payment_confirmation")
    expect(bank.reload.balance_cents).to eq(0)
  end
end
