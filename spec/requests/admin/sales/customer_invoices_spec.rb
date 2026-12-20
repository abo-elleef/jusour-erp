# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Sales::CustomerInvoices", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let!(:ingredient) { create(:ingredient, company: company, ingredient_category: category, name: "Kit", unit: "kg") }
  let(:customer) { create(:customer, company: company, name: "Clinic", customer_type: "commercial") }

  before do
    Current.company = company
    sign_in owner
    StockBatch.create!(ingredient: ingredient, location: location, quantity_received: 100,
      quantity_remaining: 100, cost_per_unit_cents: 1_000, received_on: Date.current)
  end

  def line_attrs
    { "0" => { ingredient_id: ingredient.id, quantity: "5", unit: ingredient.unit, unit_price_pounds: "20" } }
  end

  it "makes the quantity field refuse fractions unless the owner allows them" do
    get new_admin_sales_customer_invoice_path
    expect(response.body).to include('data-arabic-numerals-whole-value="true"')

    Current.company = company # the request above resets it
    Setting.set("allow_fractional_sales_quantities", true)
    get new_admin_sales_customer_invoice_path
    expect(response.body).to include('data-arabic-numerals-whole-value="false"')
    expect(response.body).to include('inputmode="decimal"')
  end

  it "lists and opens the new form" do
    get admin_sales_customer_invoices_path
    expect(response).to have_http_status(:ok)
    get new_admin_sales_customer_invoice_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("customer-invoice-lines")
  end

  it "disables both save buttons after the first click, on invoices and credit notes" do
    [new_admin_sales_customer_invoice_path, new_admin_sales_credit_note_path].each do |path|
      get path
      form = Nokogiri::HTML(response.body).at_css('form[data-controller~="submit-once"]')
      expect(form["data-action"]).to eq("submit->submit-once#guard turbo:submit-end->submit-once#release")
      expect(form.css('button[data-submit-once-target="submit"]').map { |b| b["value"] }).to match_array(%w[confirm draft])
    end
  end

  describe "the same new-invoice form sent twice" do
    def form_token
      get new_admin_sales_customer_invoice_path
      Nokogiri::HTML(response.body).at_css('input[name="customer_invoice[submission_token]"]')["value"]
    end

    def submit(token, commit_action: "draft", lines: line_attrs)
      post admin_sales_customer_invoices_path, params: {
        commit_action: commit_action,
        customer_invoice: { customer_id: customer.id, location_id: location.id, invoice_date: Date.current,
                            fulfillment_method: "pickup", payment_method: "on_account",
                            submission_token: token, customer_invoice_lines_attributes: lines }
      }
    end

    def invoices = CustomerInvoice.unscoped.where(company_id: company.id)

    it "saves one invoice, moves stock once and opens the first one" do
      token = form_token
      submit(token, commit_action: "confirm")
      invoice = invoices.sole
      expect(invoice).to be_confirmed

      submit(token, commit_action: "confirm")

      expect(invoices.sole).to eq(invoice)
      expect(response).to redirect_to(admin_sales_customer_invoice_path(invoice))
      expect(flash[:notice]).to include(invoice.invoice_number)
      expect(StockAdjustment.unscoped.where(source_id: invoice.id).count).to eq(1)
    end

    it "still saves two identical sales made from two opened forms" do
      2.times { submit(form_token) }
      expect(invoices.count).to eq(2)
    end

    it "keeps the token after a refused save, so the corrected form saves" do
      token = form_token
      submit(token, lines: { "0" => line_attrs["0"].merge(quantity: "-1") })
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include(token)

      submit(token)
      expect(invoices.count).to eq(1)
    end

    it "opens the first invoice when both requests passed the first check" do
      token = form_token
      submit(token)
      # The parallel request looked before the first one was saved.
      calls = 0
      allow_any_instance_of(Admin::Sales::CustomerInvoicesController)
        .to receive(:redirect_to_already_saved).and_wrap_original do |original|
          (calls += 1) == 1 ? false : original.call
        end

      submit(token)

      expect(calls).to eq(2)
      expect(invoices.count).to eq(1)
      expect(response).to redirect_to(admin_sales_customer_invoice_path(invoices.sole))
    end
  end

  describe "new invoice defaults" do
    it "starts on delivery from the flagged sales branch, not the first location" do
      create(:location, company: company, name: "A Central kitchen", location_type: "central_kitchen", position: 0)
      branch = create(:location, company: company, name: "Z Shop", position: 9, default_sales_location: true)

      get new_admin_sales_customer_invoice_path(locale: "en")

      page = Nokogiri::HTML(response.body)
      expect(page.at_css('select[name="customer_invoice[fulfillment_method]"] option[selected]')["value"]).to eq("delivery")
      expect(page.at_css('select[name="customer_invoice[location_id]"] option[selected]')["value"]).to eq(branch.id)
    end

    it "falls back to the first branch over a central kitchen when none is flagged" do
      location.update!(position: 5)
      create(:location, company: company, name: "A Central kitchen", location_type: "central_kitchen", position: 0)

      Current.company = company
      expect(Location.default_sales_location).to eq(location)
    end

    it "keeps only one flagged sales branch" do
      first = create(:location, company: company, default_sales_location: true)
      second = create(:location, company: company)
      second.update!(default_sales_location: true)

      expect(first.reload.default_sales_location).to be(false)
    end
  end

  describe "new customer from the invoice form" do
    it "links to the new customer page and comes back with the new customer picked" do
      get new_admin_sales_customer_invoice_path
      expect(response.body).to include(new_admin_customer_path(for: "invoice"))

      post admin_customers_path, params: { for: "invoice", customer: { name: "Fresh Buyer", phone: "01099988877" } }
      created = Customer.find_by!(name: "Fresh Buyer")
      expect(response).to redirect_to(new_admin_sales_customer_invoice_path(customer_id: created.id))

      follow_redirect!
      hidden = Nokogiri::HTML(response.body).at_css("input[type=hidden][name='customer_invoice[customer_id]']")
      expect(hidden["value"]).to eq(created.id)
    end
  end

  describe "salesperson on the index" do
    let(:rep_role) do
      Role.create!(company: company, name: "Sales rep", key: "rep",
                   permissions: %w[dashboard:view customers:manage leads:view leads:manage])
    end
    let(:rep) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Rana Rep") }

    def invoice_for(salesperson:, recorded_by: owner)
      inv = CustomerInvoice.new(company: company, customer: customer, user: recorded_by,
        salesperson: salesperson, location: location, invoice_date: Date.current)
      inv.customer_invoice_lines.build(ingredient: ingredient, quantity: 1,
        unit: ingredient.unit, unit_price_cents: 100)
      inv.save!
      inv
    end

    it "shows, sorts and filters by who sold each invoice" do
      owner.update!(name: "Omar Owner")
      by_rep = invoice_for(salesperson: rep)
      by_owner = invoice_for(salesperson: nil)
      # An older row with no salesperson counts as sold by whoever recorded it.
      CustomerInvoice.where(id: by_owner.id).update_all(salesperson_id: nil)

      get admin_sales_customer_invoices_path(locale: "en")
      expect(response.body).to include("Salesperson", "Rana Rep", "Omar Owner")
      expect(response.body).to include(%(href="#{admin_user_path(rep, locale: "en")}"))
                                .or include(%(href="#{admin_user_path(rep)}"))
      expect(response.body).to include('data-testid="invoice-salesperson-select"')

      get admin_sales_customer_invoices_path(sort: "salesperson", dir: "asc", locale: "en")
      expect(response.body.index(by_owner.invoice_number)).to be < response.body.index(by_rep.invoice_number)
      get admin_sales_customer_invoices_path(sort: "salesperson", dir: "desc", locale: "en")
      expect(response.body.index(by_rep.invoice_number)).to be < response.body.index(by_owner.invoice_number)

      get admin_sales_customer_invoices_path(salesperson_id: rep.id, locale: "en")
      expect(response.body).to include(by_rep.invoice_number)
      expect(response.body).not_to include(by_owner.invoice_number)

      get admin_sales_customer_invoices_path(salesperson_id: owner.id, locale: "en")
      expect(response.body).to include(by_owner.invoice_number)
      expect(response.body).not_to include(by_rep.invoice_number)
    end

    it "gives a rep who only sees their own invoices no salesperson filter" do
      invoice_for(salesperson: rep, recorded_by: rep)
      sign_out owner
      sign_in rep
      expect(::Sales::OwnershipScope.for(rep)).to be_limited

      get admin_sales_customer_invoices_path(locale: "en")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Rana Rep")
      expect(response.body).not_to include('data-testid="invoice-salesperson-select"')
    end
  end

  describe "settling at the counter" do
    it "creates and confirms a cash sale in one go, with no receivable" do
      post admin_sales_customer_invoices_path, params: {
        commit_action: "confirm",
        customer_invoice: { customer_id: customer.id, location_id: location.id,
          invoice_date: Date.current, payment_method: "cash",
          customer_invoice_lines_attributes: line_attrs }
      }

      inv = CustomerInvoice.last
      expect(inv.payment_method).to eq("cash")
      expect(inv.status).to eq("confirmed")
      expect(inv.payment_status).to eq("paid")
      expect(inv.treasury).to eq(owner.assigned_treasury)
      expect(customer.reload.ar_balance_cents).to eq(0)
    end

    it "defaults to on account when nothing is chosen" do
      post admin_sales_customer_invoices_path, params: {
        commit_action: "draft",
        customer_invoice: { customer_id: customer.id, location_id: location.id,
          invoice_date: Date.current, customer_invoice_lines_attributes: line_attrs }
      }

      expect(CustomerInvoice.last.payment_method).to eq("on_account")
    end

    it "offers walk-in customers, not only commercial ones" do
      walk_in = create(:customer, company: company, name: "Dr Walk-in", customer_type: "regular")

      get new_admin_sales_customer_invoice_path(locale: "en")
      expect(response.body).to include(walk_in.name)
    end
  end

  describe "historical (imported) documents" do
    let!(:historical) do
      inv = CustomerInvoice.new(company: company, customer: customer, user: owner,
        location: location, invoice_date: Date.new(2026, 1, 3), legacy_number: "2052",
        notes: "Legacy invoice #2052")
      inv.customer_invoice_lines.build(ingredient: ingredient, quantity: 5,
        unit: ingredient.unit, unit_price_cents: 20_000)
      inv.save!
      inv.update_columns(status: "historical")
      inv
    end

    it "shows them on the index under their own filter" do
      get admin_sales_customer_invoices_path(status: "historical", locale: "en")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(historical.invoice_number)
      expect(response.body).to include("Historical")
    end

    it "excludes them from the draft filter and the outstanding total" do
      get admin_sales_customer_invoices_path(status: "draft", locale: "en")
      expect(response.body).not_to include(historical.invoice_number)
      expect(CustomerInvoice.outstanding.sum(:total_cents)).to eq(0)
    end

    it "filters the index to one customer" do
      other = create(:customer, company: company, name: "Other clinic", customer_type: "commercial")
      other_inv = CustomerInvoice.new(company: company, customer: other, user: owner,
        location: location, invoice_date: Date.current)
      other_inv.customer_invoice_lines.build(ingredient: ingredient, quantity: 1,
        unit: ingredient.unit, unit_price_cents: 1_000)
      other_inv.save!

      get admin_sales_customer_invoices_path(customer_id: customer.id, locale: "en")
      expect(response.body).to include(historical.invoice_number)
      expect(response.body).not_to include(other_inv.invoice_number)
    end

    it "filters the index by invoice date range and ignores a malformed date" do
      get admin_sales_customer_invoices_path(from_date: "2026-01-01", to_date: "2026-01-31", locale: "en")
      expect(response.body).to include(historical.invoice_number)

      get admin_sales_customer_invoices_path(from_date: "2026-01-04", locale: "en")
      expect(response.body).not_to include(historical.invoice_number)

      get admin_sales_customer_invoices_path(to_date: "not-a-date", locale: "en")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(historical.invoice_number)
    end

    it "sorts the index by a chosen column, keeps the sort on filter links, and ignores unknown columns" do
      big = CustomerInvoice.new(company: company, customer: customer, user: owner,
        location: location, invoice_date: Date.new(2025, 6, 1))
      big.customer_invoice_lines.build(ingredient: ingredient, quantity: 50,
        unit: ingredient.unit, unit_price_cents: 10_000)
      big.save!

      get admin_sales_customer_invoices_path(locale: "en")
      expect(response.body.index(historical.invoice_number)).to be < response.body.index(big.invoice_number)

      get admin_sales_customer_invoices_path(sort: "total", dir: "desc", locale: "en")
      expect(response.body.index(big.invoice_number)).to be < response.body.index(historical.invoice_number)
      expect(response.body).to include("sort=total")
      expect(response.body).to match(/type="hidden" name="sort"[^>]*value="total"/)

      get admin_sales_customer_invoices_path(sort: "total", dir: "asc", locale: "en")
      expect(response.body.index(historical.invoice_number)).to be < response.body.index(big.invoice_number)

      # Historical shows "—" for balance, so it sorts last even though its
      # stored total (1,000) is bigger than this small draft's balance.
      small = CustomerInvoice.new(company: company, customer: customer, user: owner,
        location: location, invoice_date: Date.current)
      small.customer_invoice_lines.build(ingredient: ingredient, quantity: 1,
        unit: ingredient.unit, unit_price_cents: 100)
      small.save!
      get admin_sales_customer_invoices_path(sort: "balance", dir: "desc", locale: "en")
      expect(response.body.index(small.invoice_number)).to be < response.body.index(historical.invoice_number)

      get admin_sales_customer_invoices_path(sort: "id; DROP TABLE users", dir: "sideways", locale: "en")
      expect(response).to have_http_status(:ok)
    end

    it "lists them on the customer page's Invoices tab, with a link to the invoice; no Orders tab without orders" do
      get admin_customer_path(customer, locale: "en", tab: "invoices"), headers: { "Turbo-Frame" => "customer_tab" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Sales invoices")
      expect(response.body).to include(admin_sales_customer_invoice_path(historical))
      expect(response.body).not_to include(admin_customer_path(customer, tab: "orders"))
    end

    it "offers a New invoice link on the Invoices tab that opens the form with this customer picked" do
      get admin_customer_path(customer, locale: "en", tab: "invoices"), headers: { "Turbo-Frame" => "customer_tab" }
      expect(response.body).to include(CGI.escapeHTML(new_admin_sales_customer_invoice_path(customer_id: customer.id)))
    end

    it "links the customer, location and seller from the invoice header" do
      get admin_sales_customer_invoice_path(historical, locale: "en")
      expect(response.body).to include(admin_customer_path(customer))
      expect(response.body).to include(admin_location_path(location))
      expect(response.body).to include(admin_user_path(owner))
    end

    it "explains itself on the show page instead of offering a payment form" do
      get admin_sales_customer_invoice_path(historical, locale: "en")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Imported from the previous system")
      expect(response.body).not_to include("Record a payment")
      expect(response.body).not_to include("Confirm sale")
    end

    it "refuses to confirm one" do
      post confirm_admin_sales_customer_invoice_path(historical)
      expect(historical.reload.status).to eq("historical")
      expect(customer.reload.ar_balance_cents).to eq(0)
    end
  end

  it "shows each line as a phone card, keeping the table for wider screens and print" do
    post admin_sales_customer_invoices_path, params: {
      commit_action: "draft",
      customer_invoice: { customer_id: customer.id, location_id: location.id,
        invoice_date: Date.current, customer_invoice_lines_attributes: line_attrs }
    }
    inv = CustomerInvoice.last

    get admin_sales_customer_invoice_path(inv, locale: "en")

    page = Nokogiri::HTML(response.body)
    card = page.at_css('[data-testid="invoice-lines-cards"] li')
    expect(card.text).to include("Kit", "100.00")
    expect(card.text.squish).to include("× 20.00")
    expect(page.at_css('[data-testid="invoice-lines-cards"]')["class"]).to include("sm:hidden", "print:hidden")
    expect(page.at_css("section tbody")["class"]).to include("hidden", "sm:table-row-group", "print:table-row-group")
    expect(page.at_css("section tfoot")["class"].to_s).not_to include("hidden")
  end

  it "creates a draft" do
    expect {
      post admin_sales_customer_invoices_path, params: {
        commit_action: "draft",
        customer_invoice: { customer_id: customer.id, location_id: location.id,
          invoice_date: Date.current, customer_invoice_lines_attributes: line_attrs }
      }
    }.to change(CustomerInvoice, :count).by(1)

    inv = CustomerInvoice.last
    expect(inv.status).to eq("draft")
    expect(inv.total_cents).to eq(10_000) # 5 × 20.00
    expect(response).to redirect_to(admin_sales_customer_invoice_path(inv))
  end

  describe "typed unit price" do
    before { ingredient.update!(selling_price_cents: 2_000, cost_per_unit_cents: 1_500) }

    it "offers an editable price box that takes Arabic-Indic digits" do
      get new_admin_sales_customer_invoice_path
      expect(response.body).to match(/<input[^>]*data-role="price"[^>]*>/)
      price_input = response.body[/<input[^>]*data-role="price"[^>]*>/]
      expect(price_input).to include('type="text"', 'inputmode="decimal"', "arabic-numerals")
      expect(price_input).not_to include('type="hidden"')
    end

    it "saves a typed price, flags it as changed, and shows the badge" do
      post admin_sales_customer_invoices_path, params: {
        commit_action: "draft",
        customer_invoice: { customer_id: customer.id, location_id: location.id, invoice_date: Date.current,
          customer_invoice_lines_attributes: { "0" => { ingredient_id: ingredient.id, quantity: "2",
                                                         unit: ingredient.unit, unit_price_pounds: "17.5" } } }
      }

      inv = CustomerInvoice.last
      line = inv.customer_invoice_lines.first
      expect(line.unit_price_cents).to eq(1_750)
      expect(line.price_overridden).to be(true)
      expect(inv.total_cents).to eq(3_500)

      follow_redirect!
      expect(response.body).to include(I18n.t("sales.customer_invoices.show.price_changed"))
    end

    it "does not mark a line whose price was left at the selling price" do
      post admin_sales_customer_invoices_path, params: {
        commit_action: "draft",
        customer_invoice: { customer_id: customer.id, location_id: location.id, invoice_date: Date.current,
          customer_invoice_lines_attributes: { "0" => { ingredient_id: ingredient.id, quantity: "2",
                                                         unit: ingredient.unit, unit_price_pounds: "20.00" } } }
      }

      expect(CustomerInvoice.last.customer_invoice_lines.first.price_overridden).to be(false)
      follow_redirect!
      expect(response.body).not_to include(I18n.t("sales.customer_invoices.show.price_changed"))
    end
  end

  describe "payment proof image" do
    let(:treasury) do
      Treasury.create!(name: "Bank", treasury_type: "bank", balance_cents: 0, opening_balance_cents: 0, company: company)
    end
    let(:proof) { fixture_file_upload("storefront_product.png", "image/png") }

    def online_params(method, **extra)
      { customer_id: customer.id, location_id: location.id, invoice_date: Date.current,
        payment_method: "online", sales_payment_method_id: method.id,
        customer_invoice_lines_attributes: line_attrs }.merge(extra)
    end

    context "when the method requires it" do
      let(:method) { create(:sales_payment_method, company: company, treasury: treasury, name: "InstaPay", requires_proof_image: true) }

      it "saves the draft but refuses to confirm without the image, with an Arabic message" do
        post admin_sales_customer_invoices_path, params: { commit_action: "confirm", locale: "ar",
                                                           customer_invoice: online_params(method) }

        inv = CustomerInvoice.last
        expect(inv.status).to eq("draft")
        expect(flash[:alert]).to eq(I18n.t("sales.customer_invoices.errors.payment_proof_missing", method: "InstaPay", locale: :ar))

        get admin_sales_customer_invoice_path(inv)
        expect(response.body).to include(I18n.t("sales.customer_invoices.show.payment_proof_missing", method: "InstaPay"))

        post confirm_admin_sales_customer_invoice_path(inv)
        expect(inv.reload.status).to eq("draft")
      end

      it "confirms once the image is attached from the show page" do
        post admin_sales_customer_invoices_path, params: { commit_action: "draft", customer_invoice: online_params(method) }
        inv = CustomerInvoice.last

        patch attach_payment_proof_image_admin_sales_customer_invoice_path(inv),
          params: { customer_invoice: { payment_proof_image: proof } }
        post confirm_admin_sales_customer_invoice_path(inv)

        expect(inv.reload.status).to eq("pending_payment_confirmation")

        get admin_sales_customer_invoice_path(inv)
        doc = Nokogiri::HTML(response.body)
        expect(doc.at_css("[data-testid='payment-proof'] img")).to be_present
        expect(doc.css("img[alt='#{I18n.t("sales.customer_invoices.show.payment_proof")}']").size).to eq(2) # + large, for the approver

        inv.update_columns(status: "void")
        get admin_sales_customer_invoice_path(inv)
        doc = Nokogiri::HTML(response.body)
        expect(doc.at_css("[data-testid='payment-proof'] img")).to be_present
        expect(doc.at_css("input[type='file']")).to be_nil
      end

      it "accepts the image on the form itself" do
        post admin_sales_customer_invoices_path, params: { commit_action: "confirm",
                                                           customer_invoice: online_params(method, payment_proof_image: proof) }

        inv = CustomerInvoice.last
        expect(inv.payment_proof_image).to be_attached
        expect(inv.status).to eq("pending_payment_confirmation")
      end
    end

    it "confirms without an image when the method doesn't require one" do
      method = create(:sales_payment_method, company: company, treasury: treasury, name: "CIB")
      post admin_sales_customer_invoices_path, params: { commit_action: "confirm", customer_invoice: online_params(method) }

      expect(CustomerInvoice.last.status).to eq("pending_payment_confirmation")
    end
  end

  it "creates and confirms in one step (raises AR, deducts stock)" do
    post admin_sales_customer_invoices_path, params: {
      commit_action: "confirm",
      customer_invoice: { customer_id: customer.id, location_id: location.id,
        invoice_date: Date.current, customer_invoice_lines_attributes: line_attrs }
    }
    inv = CustomerInvoice.last
    expect(inv.status).to eq("confirmed")
    expect(customer.reload.ar_balance_cents).to eq(10_000)
    expect(ingredient.stock_batches.sum(:quantity_remaining).to_d).to eq(95)
    expect(response).to redirect_to(admin_sales_customer_invoice_path(inv))
  end

  it "collects a confirmed invoice by receipt voucher, not from the invoice page" do
    inv = CustomerInvoice.new(company: company, customer: customer, user: owner, location: location, invoice_date: Date.current)
    inv.customer_invoice_lines.build(ingredient: ingredient, quantity: 5, unit: ingredient.unit, unit_price_cents: 2_000)
    inv.save!
    Sales::ConfirmCustomerInvoiceService.new(inv, owner).call
    treasury = Treasury.create!(name: "Cash", treasury_type: "cash_drawer", balance_cents: 0, opening_balance_cents: 0, company: company)

    get admin_sales_customer_invoice_path(inv)
    expect(response.body).to include(
      ERB::Util.html_escape(new_admin_accounting_voucher_path(direction: Voucher::RECEIPT, settles: "CustomerInvoice:#{inv.id}"))
    )
    expect(response.body).not_to include("record_payment")

    post admin_accounting_vouchers_path, params: {
      voucher: { direction: Voucher::RECEIPT, treasury_id: treasury.id, amount_pounds: "40",
                 voucher_date: Date.current.to_s },
      settles: "CustomerInvoice:#{inv.id}"
    }

    expect(customer.reload.ar_balance_cents).to eq(6_000) # 10,000 - 4,000
    expect(treasury.reload.balance_cents).to eq(4_000)
    expect(inv.reload.amount_paid_cents).to eq(4_000)
    expect(inv.payment_status).to eq("partially_paid")
  end

  it "credits the sale to a chosen teammate (for their bonus)" do
    mate = create(:user, company: company, name: "Teammate")
    post admin_sales_customer_invoices_path, params: {
      commit_action: "draft",
      customer_invoice: { customer_id: customer.id, location_id: location.id, invoice_date: Date.current,
        salesperson_id: mate.id, customer_invoice_lines_attributes: line_attrs }
    }
    expect(CustomerInvoice.last.salesperson).to eq(mate)
    expect(CustomerInvoice.last.user).to eq(owner) # recorder is still the current user
  end

  it "defaults the salesperson to the recorder when none is chosen" do
    post admin_sales_customer_invoices_path, params: {
      commit_action: "draft",
      customer_invoice: { customer_id: customer.id, location_id: location.id, invoice_date: Date.current,
        customer_invoice_lines_attributes: line_attrs }
    }
    expect(CustomerInvoice.last.salesperson).to eq(owner)
  end

  it "is hidden for a restaurant company (feature off)" do
    company.update!(business_type: "restaurant")
    get admin_sales_customer_invoices_path
    expect(response).to redirect_to(admin_root_path)
  end

  describe "cancelling a confirmed invoice" do
    let(:invoice) do
      inv = CustomerInvoice.new(company: company, customer: customer, user: owner,
        location: location, invoice_date: Date.current)
      inv.customer_invoice_lines.build(ingredient: ingredient, quantity: 2, unit: ingredient.unit, unit_price_cents: 5_000)
      inv.save!
      Sales::ConfirmCustomerInvoiceService.new(inv, owner).call
      inv.reload
    end

    it "shows the cancel section and cancels with a reason" do
      get admin_sales_customer_invoice_path(invoice, locale: "en")
      expect(response.body).to include("Cancel invoice")

      patch void_admin_sales_customer_invoice_path(invoice), params: { void_reason: "Wrong items" }

      expect(response).to redirect_to(admin_sales_customer_invoice_path(invoice))
      invoice.reload
      expect(invoice.status).to eq("void")
      expect(invoice.void_reason).to eq("Wrong items")
      expect(invoice.voided_by).to eq(owner)
      expect(customer.reload.ar_balance_cents).to eq(0)

      get admin_sales_customer_invoice_path(invoice, locale: "en")
      expect(response.body).to include("Reason: Wrong items")
      expect(response.body).not_to include('name="void_reason"')
    end

    it "puts cancel in the header on every tab, with its reason in a dialog" do
      %w[details timeline].each do |tab|
        get admin_sales_customer_invoice_path(invoice, tab: tab)
        form = Nokogiri::HTML(response.body).at_css("dialog#cancel-invoice-dialog form")
        expect(form["action"]).to eq(void_admin_sales_customer_invoice_path(invoice))
        expect(form.at_css('textarea[name="void_reason"][required]')).to be_present
      end
    end

    it "disables cancel and says why when something has to be undone first" do
      invoice.update_columns(dispatched_at: Time.current)
      get admin_sales_customer_invoice_path(invoice, locale: "en")

      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css("dialog#cancel-invoice-dialog")).to be_nil
      button = doc.css("button[aria-disabled='true']").find { |b| b.text.strip == "Cancel invoice" }
      expect(button.parent.at_css("[role='tooltip']").text)
        .to eq(I18n.t("sales.customer_invoices.errors.cancel_dispatched", locale: :en))
    end

    it "offers the receipt voucher on the balance due row only while money is owed" do
      link = "tfoot a[href='#{new_admin_accounting_voucher_path(direction: Voucher::RECEIPT, settles: "CustomerInvoice:#{invoice.id}")}']"
      get admin_sales_customer_invoice_path(invoice)
      expect(Nokogiri::HTML(response.body).at_css(link)).to be_present

      invoice.update_columns(amount_paid_cents: invoice.total_cents)
      get admin_sales_customer_invoice_path(invoice)
      expect(Nokogiri::HTML(response.body).at_css(link)).to be_nil
    end

    it "refuses without a reason and leaves the invoice confirmed" do
      patch void_admin_sales_customer_invoice_path(invoice), params: { void_reason: "" }

      expect(response).to redirect_to(admin_sales_customer_invoice_path(invoice))
      expect(invoice.reload.status).to eq("confirmed")
      expect(customer.reload.ar_balance_cents).to eq(10_000)
    end
  end

  describe "delivery address" do
    let(:shipping_company) { create(:shipping_company, company: company) }

    it "saves the typed address on the invoice and on the customer" do
      post admin_sales_customer_invoices_path, params: {
        commit_action: "draft",
        customer_invoice: { customer_id: customer.id, location_id: location.id, invoice_date: Date.current,
          fulfillment_method: "delivery", shipping_company_id: shipping_company.id,
          delivery_address: "5 Tahrir Sq", save_address_to_customer: "1",
          customer_invoice_lines_attributes: line_attrs }
      }

      expect(CustomerInvoice.last.delivery_address).to eq("5 Tahrir Sq")
      expect(customer.reload.default_address.address).to eq("5 Tahrir Sq")
    end

    it "prefills the new form with the customer's default address" do
      customer.addresses.create!(address: "Main St 7")

      get new_admin_sales_customer_invoice_path(customer_id: customer.id, locale: "en")

      expect(response.body).to include("Main St 7")
    end

    it "starts a new invoice on online payment when the company has an online method" do
      treasury = Treasury.create!(name: "Bank", treasury_type: "bank", balance_cents: 0, opening_balance_cents: 0, company: company)
      create(:sales_payment_method, company: company, treasury: treasury, name: "InstaPay")

      get new_admin_sales_customer_invoice_path(locale: "en")

      expect(response.body).to match(/<option selected="selected" value="online">/)
    end

    it "keeps on account as the default when the company has no online method" do
      get new_admin_sales_customer_invoice_path(locale: "en")

      expect(response.body).to match(/<option selected="selected" value="on_account">/)
    end

    it "lists a customer's saved addresses as JSON, default first" do
      customer.addresses.create!(address: "Second", label: "Branch")
      customer.addresses.create!(address: "First", is_default: true)

      get customer_addresses_admin_sales_customer_invoices_path(customer_id: customer.id), as: :json

      expect(response.parsed_body.pluck("address")).to eq(%w[First Second])
    end

    it "returns nothing for a customer of another company" do
      other = create(:customer, company: create(:company))
      other.addresses.create!(address: "Hidden")

      get customer_addresses_admin_sales_customer_invoices_path(customer_id: other.id), as: :json

      expect(response.parsed_body).to eq([])
    end
  end

  describe "paying by customer credit plus another method" do
    let!(:bank) { Treasury.create!(name: "Bank", treasury_type: "bank", balance_cents: 0, opening_balance_cents: 0, company: company) }
    let(:method) { create(:sales_payment_method, company: company, treasury: bank, name: "InstaPay") }

    it "goes from the form through approval, showing both parts on every page" do
      Accounting::CustomerArLedgerService.new(customer).credit!(amount_cents: 4_000, user: owner, occurred_on: Date.current)
      post admin_sales_customer_invoices_path, params: { commit_action: "draft", customer_invoice: {
        customer_id: customer.id, location_id: location.id, invoice_date: Date.current, fulfillment_method: "pickup",
        payment_method: "online", sales_payment_method_id: method.id, use_customer_credit: "1",
        customer_invoice_lines_attributes: line_attrs
      } }
      invoice = CustomerInvoice.unscoped.order(:created_at).last
      expect(invoice.use_customer_credit).to be(true)

      get admin_sales_customer_invoices_path(locale: "en")
      shows_parts = lambda do
        [admin_sales_customer_invoice_path(invoice), print_admin_sales_customer_invoice_path(invoice, size: "a4")].each do |path|
          get path
          expect(response).to have_http_status(:ok)
          expect(response.body).to include("From customer credit + Online payment · InstaPay", "40.00", "60.00")
        end
      end

      shows_parts.call
      get edit_admin_sales_customer_invoice_path(invoice)
      expect(response.body).to include("Use customer credit first")

      post confirm_admin_sales_customer_invoice_path(invoice)
      expect(invoice.reload.status).to eq("pending_payment_confirmation")
      shows_parts.call
      Notification.find_by!("params->>'message_key' = 'customer_invoice_payment_pending'").update!(recipient: owner)
      get admin_notifications_path
      expect(Nokogiri::HTML(response.body).text.squish).to include("Clinic's invoice (#{invoice.invoice_number}) is awaiting payment confirmation: 60.00.")

      post approve_payment_admin_sales_customer_invoice_path(invoice)
      expect(invoice.reload.status).to eq("confirmed")
      shows_parts.call
      get admin_sales_customer_invoice_path(invoice, tab: "timeline")
      expect(response.body).to include("From customer credit")
      get admin_sales_customer_invoices_path
      expect(response.body).to include("Online payment + credit")
    end

    it "frees the held credit when the payment is rejected" do
      Accounting::CustomerArLedgerService.new(customer).credit!(amount_cents: 4_000, user: owner, occurred_on: Date.current)
      invoice = CustomerInvoice.new(company: company, customer: customer, user: owner, location: location,
        invoice_date: Date.current, payment_method: "online", sales_payment_method: method, use_customer_credit: true)
      invoice.customer_invoice_lines.build(ingredient: ingredient, quantity: 5, unit: ingredient.unit, unit_price_cents: 2_000)
      invoice.save!
      post confirm_admin_sales_customer_invoice_path(invoice)
      post reject_payment_admin_sales_customer_invoice_path(invoice)

      Current.company = company
      expect(invoice.reload).to have_attributes(status: "draft", customer_credit_cents: 0, use_customer_credit: true)
      expect(customer.reload.available_credit_cents).to eq(4_000)
    end
  end

  describe "GET customer_credit" do
    it "returns what the customer can spend from their credit" do
      Accounting::CustomerArLedgerService.new(customer).credit!(amount_cents: 25_000, user: owner, occurred_on: Date.current)

      get customer_credit_admin_sales_customer_invoices_path(customer_id: customer.id), as: :json

      expect(response.parsed_body["cents"]).to eq(25_000)
      expect(response.parsed_body["label"]).to include("250.00")
    end

    it "returns zero for a customer of another company" do
      other = create(:customer, company: create(:company))

      get customer_credit_admin_sales_customer_invoices_path(customer_id: other.id), as: :json

      expect(response.parsed_body["cents"]).to eq(0)
    end
  end
end
