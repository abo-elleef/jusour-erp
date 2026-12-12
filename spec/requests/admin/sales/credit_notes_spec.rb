# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::Sales::CreditNotes", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company, business_type: "distribution") }
  let(:owner) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }
  let(:category) { create(:ingredient_category, company: company) }
  let(:ingredient) { create(:ingredient, company: company, ingredient_category: category, name: "Kit", unit: "kg") }
  let(:customer) { create(:customer, company: company, name: "Clinic", customer_type: "commercial") }

  before do
    Current.company = company
    sign_in owner
  end

  def draft_credit_note
    cn = CreditNote.new(company: company, customer: customer, user: owner, location: location,
      credit_note_date: Date.current, restock: false)
    cn.credit_note_lines.build(ingredient: ingredient, quantity: 1, unit: ingredient.unit, unit_price_cents: 10_000)
    cn.save!
    cn
  end

  describe "GET /admin/sales/credit_notes" do
    it "lists each credit note as a phone card and a table row" do
      cn = draft_credit_note

      get admin_sales_credit_notes_path

      page = Nokogiri::HTML(response.body)
      card = page.at_css('[data-testid="credit-notes-cards"] li a')
      expect(card["href"]).to eq(admin_sales_credit_note_path(cn))
      expect(card.text).to include(cn.credit_note_number, "Clinic")
      expect(page.at_css("table tbody").text).to include(cn.credit_note_number)
    end

    it "filters by customer, status, date, creator and number, with no Apply button" do
      other_customer = create(:customer, company: company, name: "Pharmacy", customer_type: "commercial")
      clerk = create(:user, company: company, name: "Clerk")
      mine = draft_credit_note
      old = draft_credit_note.tap { |cn| cn.update_columns(credit_note_date: 10.days.ago.to_date) }
      theirs = draft_credit_note.tap { |cn| cn.update_columns(customer_id: other_customer.id, user_id: clerk.id, status: "void") }

      get admin_sales_credit_notes_path
      form = Nokogiri::HTML(response.body).at_css('[data-testid="credit-notes-filters"]')
      expect(form["data-action"]).to eq("change->auto-submit#submitOnChange")
      expect(form.css('input[type="submit"], button[type="submit"]')).to be_empty

      get admin_sales_credit_notes_path(customer_id: other_customer.id)
      expect(response.body).to include(theirs.credit_note_number)
      expect(response.body).not_to include(mine.credit_note_number)

      get admin_sales_credit_notes_path(status: "void")
      expect(response.body).to include(theirs.credit_note_number)
      expect(response.body).not_to include(mine.credit_note_number)

      get admin_sales_credit_notes_path(user_id: clerk.id)
      expect(response.body).to include(theirs.credit_note_number)
      expect(response.body).not_to include(old.credit_note_number)

      get admin_sales_credit_notes_path(from_date: 5.days.ago.to_date.iso8601, to_date: "not-a-date")
      expect(response.body).to include(mine.credit_note_number)
      expect(response.body).not_to include(old.credit_note_number)

      get admin_sales_credit_notes_path(q: old.credit_note_number)
      expect(response.body).to include(old.credit_note_number)
      expect(response.body).not_to include(mine.credit_note_number)
    end

    it "finds a credit note by its invoice number and sorts by a chosen column" do
      invoice = CustomerInvoice.new(company: company, customer: customer, user: owner, location: location,
        invoice_date: Date.current)
      invoice.customer_invoice_lines.build(ingredient: ingredient, quantity: 1, unit: ingredient.unit, unit_price_cents: 100)
      invoice.save!
      small = draft_credit_note
      big = draft_credit_note.tap { |cn| cn.update_columns(total_cents: 999_999, customer_invoice_id: invoice.id) }

      get admin_sales_credit_notes_path(q: invoice.invoice_number)
      expect(response.body).to include(big.credit_note_number)
      expect(response.body).not_to include(small.credit_note_number)

      get admin_sales_credit_notes_path(sort: "total", dir: "asc")
      expect(response.body.index(small.credit_note_number)).to be < response.body.index(big.credit_note_number)
      get admin_sales_credit_notes_path(sort: "total", dir: "desc")
      expect(response.body.index(big.credit_note_number)).to be < response.body.index(small.credit_note_number)
      get admin_sales_credit_notes_path(sort: "nonsense")
      expect(response).to have_http_status(:ok)
    end
  end

  describe "Credit notes tab on the customer page" do
    it "lists the customer's credit notes with a count, links, and a New button with the customer picked" do
      invoice = CustomerInvoice.new(company: company, customer: customer, user: owner, location: location,
        invoice_date: Date.current)
      invoice.customer_invoice_lines.build(ingredient: ingredient, quantity: 1, unit: ingredient.unit, unit_price_cents: 100)
      invoice.save!
      mine = draft_credit_note.tap { |cn| cn.update_columns(customer_invoice_id: invoice.id) }
      other_customer = create(:customer, company: company, name: "Pharmacy", customer_type: "commercial")
      theirs = draft_credit_note.tap { |cn| cn.update_columns(customer_id: other_customer.id) }

      get admin_customer_path(customer, locale: "en", tab: "credit_notes"), headers: { "Turbo-Frame" => "customer_tab" }

      expect(response).to have_http_status(:ok)
      page = Nokogiri::HTML(response.body)
      tab = page.css("nav a").find { |a| a["href"].include?("tab=credit_notes") }
      expect(tab.text).to include("Credit notes", "1")
      expect(tab["aria-current"]).to eq("page")
      expect(page.at_css('[data-testid="customer-credit-notes-cards"] li a')["href"]).to eq(admin_sales_credit_note_path(mine))
      table = page.at_css("table tbody")
      expect(table.text).to include(mine.credit_note_number)
      expect(table.css("a").map { |a| a["href"] }).to include(admin_sales_customer_invoice_path(invoice), admin_user_path(owner))
      expect(response.body).not_to include(theirs.credit_note_number)
      new_button = page.at_css('[data-testid="customer-new-credit-note"]')
      expect(new_button["href"]).to eq(new_admin_sales_credit_note_path(customer_id: customer.id))
      expect(new_button["data-turbo-frame"]).to eq("_top")
    end

    it "says so when the customer has none" do
      get admin_customer_path(customer, locale: "en", tab: "credit_notes"), headers: { "Turbo-Frame" => "customer_tab" }
      expect(response.body).to include("No credit notes yet.")
    end

    it "opens the new credit note form with that customer picked" do
      get new_admin_sales_credit_note_path(customer_id: customer.id, locale: "en")
      hidden = Nokogiri::HTML(response.body).at_css('input[type="hidden"][name="credit_note[customer_id]"]')
      expect(hidden["value"]).to eq(customer.id.to_s)
    end

    it "has no Credit notes tab for a restaurant" do
      restaurant = create(:company, business_type: "restaurant")
      chef_owner = create(:user, :owner, company: restaurant)
      guest = create(:customer, company: restaurant, name: "Guest")
      Current.company = restaurant
      sign_in chef_owner

      get admin_customer_path(guest, locale: "en", tab: "credit_notes"), headers: { "Turbo-Frame" => "customer_tab" }

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("tab=credit_notes")
      expect(response.body).not_to include("customer-new-credit-note")
    end
  end

  describe "returns started from a customer's invoice, and the invoice picker per customer" do
    let(:rep_role) do
      Role.create!(company: company, name: "Sales rep", key: "rep",
                   permissions: %w[dashboard:view customers:manage leads:view leads:manage])
    end

    def invoice_for(buyer, status: "confirmed")
      inv = CustomerInvoice.new(company: company, customer: buyer, user: owner, location: location,
        invoice_date: Date.current)
      inv.customer_invoice_lines.build(ingredient: ingredient, quantity: 1, unit: ingredient.unit, unit_price_cents: 100)
      inv.save!
      inv.update_columns(status: status)
      inv
    end

    def invoice_option_values(body)
      node = Nokogiri::HTML(body).at_css('[data-credit-note-invoice-filter-target="invoiceOptions"]')
      JSON.parse(node["data-searchable-select-options"]).map { |o| o["value"] }
    end

    it "shows a Return link on confirmed invoices only, on the customer's Invoices tab" do
      confirmed = invoice_for(customer)
      draft = invoice_for(customer, status: "draft")

      get admin_customer_path(customer, locale: "en", tab: "invoices"), headers: { "Turbo-Frame" => "customer_tab" }

      links = Nokogiri::HTML(response.body).css('[data-testid="customer-invoice-return"]').map { |a| a["href"] }
      expect(links.uniq).to eq([new_admin_sales_credit_note_path(customer_invoice_id: confirmed.id)])
      expect(links.size).to eq(2) # phone card and table row
      expect(response.body).not_to include(new_admin_sales_credit_note_path(customer_invoice_id: draft.id))
    end

    it "opens the new credit note with that invoice and its customer picked, listing only that customer's invoices" do
      invoice = invoice_for(customer)
      other = invoice_for(create(:customer, company: company, name: "Pharmacy", customer_type: "commercial"))

      get new_admin_sales_credit_note_path(customer_invoice_id: invoice.id)

      page = Nokogiri::HTML(response.body)
      expect(page.at_css('input[type="hidden"][name="credit_note[customer_invoice_id]"]')["value"]).to eq(invoice.id.to_s)
      expect(page.at_css('input[type="hidden"][name="credit_note[customer_id]"]')["value"]).to eq(customer.id.to_s)
      expect(invoice_option_values(response.body)).to include(invoice.id)
      expect(invoice_option_values(response.body)).not_to include(other.id)
      picker = page.at_css('[data-credit-note-invoice-filter-target="invoicePicker"]')
      expect(picker["data-searchable-select-search-url-value"]).to eq(invoice_search_admin_sales_credit_notes_path(customer_id: customer.id))
    end

    it "lists every customer's invoices when no customer is picked" do
      mine = invoice_for(customer)
      other = invoice_for(create(:customer, company: company, name: "Pharmacy", customer_type: "commercial"))

      get new_admin_sales_credit_note_path

      expect(invoice_option_values(response.body)).to include(mine.id, other.id)
    end

    it "ignores a draft invoice, and one a rep may not see" do
      rep = create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Rana Rep")
      other_rep = create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Other Rep")
      own_customer = create(:customer, company: company, name: "Mine", customer_type: "commercial", assigned_user: rep)
      their_customer = create(:customer, company: company, name: "Theirs", customer_type: "commercial", assigned_user: other_rep)
      draft = invoice_for(own_customer, status: "draft")
      theirs = invoice_for(their_customer)
      sign_in rep

      [draft, theirs].each do |inv|
        get new_admin_sales_credit_note_path(customer_invoice_id: inv.id)
        expect(response).to have_http_status(:ok)
        page = Nokogiri::HTML(response.body)
        expect(page.at_css('input[type="hidden"][name="credit_note[customer_invoice_id]"]')["value"]).to be_blank
        expect(page.at_css('input[type="hidden"][name="credit_note[customer_id]"]')["value"]).to be_blank
      end
    end

    it "searches one customer's invoices, and lists that customer's recent ones on a blank query" do
      mine = invoice_for(customer)
      other_customer = create(:customer, company: company, name: "Pharmacy", customer_type: "commercial")
      other = invoice_for(other_customer)

      get invoice_search_admin_sales_credit_notes_path(customer_id: customer.id)
      expect(response.parsed_body.map { |o| o["value"] }).to eq([mine.id])
      expect(response.parsed_body.first["customer_id"]).to eq(customer.id)

      get invoice_search_admin_sales_credit_notes_path(customer_id: customer.id, q: other.invoice_number)
      expect(response.parsed_body).to be_empty

      get invoice_search_admin_sales_credit_notes_path(q: other.invoice_number)
      expect(response.parsed_body.map { |o| o["value"] }).to eq([other.id])

      get invoice_search_admin_sales_credit_notes_path(q: "")
      expect(response.parsed_body).to be_empty
    end
  end

  describe "credit notes on the customer's Statement tab" do
    it "shows the count, total and last date of confirmed and historical ones, and the drafts waiting" do
      draft_credit_note.update_columns(status: "confirmed", total_cents: 10_000, credit_note_date: Date.new(2026, 11, 1))
      draft_credit_note.update_columns(status: "historical", total_cents: 5_000, credit_note_date: Date.new(2026, 12, 1))
      draft_credit_note.update_columns(status: "void", total_cents: 99_900, credit_note_date: Date.new(2026, 12, 5))
      draft_credit_note

      get admin_customer_path(customer, locale: "en", tab: "statement"), headers: { "Turbo-Frame" => "customer_tab" }

      section = Nokogiri::HTML(response.body).at_css('[data-testid="statement-credit-notes"]')
      values = section.css("dd").map { |dd| dd.text.squish }
      expect(values[0]).to eq("2")
      expect(values[1]).to eq("150.00")
      expect(values[2]).to eq(I18n.l(Date.new(2026, 12, 1), format: :long, locale: :en))
      expect(values[3]).to eq("1")
      expect(section.at_css("a")["href"]).to eq(admin_customer_path(customer, tab: "credit_notes"))
    end
  end

  describe "PATCH /admin/sales/credit_notes/:id/void" do
    it "voids a draft without touching the customer balance" do
      cn = draft_credit_note

      patch void_admin_sales_credit_note_path(cn)

      expect(cn.reload.status).to eq("void")
      expect(response).to redirect_to(admin_sales_credit_notes_path)
    end

    it "refuses to void a confirmed credit note" do
      cn = draft_credit_note
      Sales::ConfirmCreditNoteService.new(cn, owner).call

      patch void_admin_sales_credit_note_path(cn)

      expect(cn.reload.status).to eq("confirmed")
      expect(response).to redirect_to(admin_sales_credit_note_path(cn))
      expect(flash[:alert]).to eq(I18n.t("sales.credit_notes.flash.cannot_void"))
    end
  end

  describe "GET /admin/sales/credit_notes/new" do
    it "offers regular customers as well as commercial ones" do
      regular = create(:customer, company: company, name: "Walk-in Buyer", customer_type: "regular")
      commercial = customer

      get new_admin_sales_credit_note_path

      expect(response).to have_http_status(:ok)
      options = Nokogiri::HTML(response.body).css("[data-searchable-select-options]")
        .flat_map { |node| JSON.parse(node["data-searchable-select-options"]) rescue [] }
      expect(options.map { |o| o["value"] }).to include(regular.id, commercial.id)
    end

    it "loads every product's units in one go, not one product at a time" do
      box = Unit.find_or_create_by!(name: "box", company: company)
      Array.new(3) do |i|
        create(:ingredient, company: company, ingredient_category: category, name: "Kit #{i}", unit: "kg")
          .ingredient_units.create!(unit: box, base_units_per_unit: 10, company: company)
      end

      unit_queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        unit_queries << payload[:sql] if payload[:sql].include?(%("ingredient_units"))
      end
      get new_admin_sales_credit_note_path
      ActiveSupport::Notifications.unsubscribe(subscriber)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("box")
      expect(unit_queries.size).to eq(1)
    end
  end

  describe "new customer from the credit note form" do
    it "links to the new customer page and comes back with the new customer picked" do
      get new_admin_sales_credit_note_path
      expect(response.body).to include(new_admin_customer_path(for: "credit_note"))

      get new_admin_customer_path(for: "credit_note")
      expect(response.body).to include('name="for"')

      post admin_customers_path, params: { for: "credit_note", customer: { name: "Fresh Buyer", phone: "01099988877" } }
      created = Customer.find_by!(name: "Fresh Buyer")
      expect(response).to redirect_to(new_admin_sales_credit_note_path(customer_id: created.id))

      follow_redirect!
      hidden = Nokogiri::HTML(response.body).at_css("input[type=hidden][name='credit_note[customer_id]']")
      expect(hidden["value"]).to eq(created.id)
    end

    it "ignores any other return target" do
      post admin_customers_path, params: { for: "https://evil.example", customer: { name: "Plain Buyer", phone: "01055566677" } }
      expect(response).to redirect_to(admin_customer_path(Customer.find_by!(name: "Plain Buyer")))
    end
  end

  describe "GET /admin/sales/credit_notes/invoice_search" do
    def confirmed_invoice_for(buyer, number)
      invoice = CustomerInvoice.create!(company: company, customer: buyer, user: owner, location: location,
        invoice_date: Date.current, status: "draft",
        customer_invoice_lines_attributes: [{ ingredient_id: ingredient.id, quantity: 1, unit: "kg", unit_price_cents: 10_000 }])
      invoice.update_columns(status: "confirmed", invoice_number: number)
      invoice
    end

    it "finds any confirmed invoice by number or by the customer's name, phone or legacy code" do
      other = create(:customer, company: company, name: "Nile Dental", customer_type: "commercial",
                                phone: "01112223334", legacy_code: "ND-77")
      old = confirmed_invoice_for(other, "SI-2020-00001")
      confirmed_invoice_for(customer, "SI-2026-00500")
      draft = confirmed_invoice_for(other, "SI-2026-00900")
      draft.update_columns(status: "draft")

      %w[2020-0 nile 2223 nd-77].each do |q|
        get invoice_search_admin_sales_credit_notes_path(q: q)
        expect(JSON.parse(response.body).map { |o| o["value"] }).to eq([old.id]), "searching #{q.inspect}"
      end

      option = JSON.parse(response.body).first
      expect(option["label"]).to eq("SI-2020-00001 · Nile Dental · 100.00")
      expect(option["keywords"]).to include("01112223334", "ND-77")
    end

    it "answers nothing for a query under two characters" do
      get invoice_search_admin_sales_credit_notes_path(q: "S")
      expect(JSON.parse(response.body)).to eq([])
    end

    it "points the form's invoice picker at it" do
      get new_admin_sales_credit_note_path

      page = Nokogiri::HTML(response.body)
      picker = page.at_css("[data-searchable-select-search-url-value]")
      expect(picker["data-searchable-select-search-url-value"]).to eq(invoice_search_admin_sales_credit_notes_path)
      expect(page.at_css("form[data-customer-invoice-lines-invoice-data-url-value]")["data-customer-invoice-lines-invoice-data-url-value"]).to eq(invoice_data_admin_sales_credit_notes_path)
    end
  end

  describe "editing a credit note" do
    it "links the Edit button on a draft to the edit form" do
      cn = draft_credit_note

      get admin_sales_credit_note_path(cn)

      expect(Nokogiri::HTML(response.body).at_css("a[href='#{edit_admin_sales_credit_note_path(cn)}']")).to be_present
    end

    it "shows the edit form for a draft, posting back to the same note" do
      cn = draft_credit_note

      get edit_admin_sales_credit_note_path(cn)

      expect(response).to have_http_status(:ok)
      form = Nokogiri::HTML(response.body).at_css("form[action='#{admin_sales_credit_note_path(cn)}']")
      expect(form).to be_present
      expect(form.at_css("input[name='_method'][value='patch']")).to be_present
    end

    it "picks the invoice with a searchable select that keeps the saved invoice" do
      invoice = CustomerInvoice.create!(company: company, customer: customer, user: owner, location: location,
        invoice_date: Date.current, status: "draft",
        customer_invoice_lines_attributes: [{ ingredient_id: ingredient.id, quantity: 2, unit: "kg", unit_price_cents: 12_500 }])
      invoice.update_columns(status: "confirmed")
      cn = draft_credit_note
      cn.update_columns(customer_invoice_id: invoice.id)

      get edit_admin_sales_credit_note_path(cn)

      page = Nokogiri::HTML(response.body)
      expect(page.at_css("select[name='credit_note[customer_invoice_id]']")).to be_nil
      hidden = page.at_css("input[type='hidden'][name='credit_note[customer_invoice_id]']")
      expect(hidden["value"]).to eq(invoice.id)
      expect(hidden["data-customer-invoice-lines-target"]).to eq("invoiceSelect")
      expect(hidden.ancestors("[data-controller='searchable-select']")).to be_present
      options = JSON.parse(hidden.ancestors("[data-searchable-select-options]").first["data-searchable-select-options"])
      expect(options.map { |o| o["label"] }).to include("#{invoice.invoice_number} · Clinic · #{ApplicationController.helpers.format_amount(invoice.reload.total_cents)}")
      expect(invoice.total_cents).to be_positive
    end

    it "picks the customer with a searchable select that finds them by phone too" do
      customer.update!(phone: "01001234567")
      cn = draft_credit_note

      get edit_admin_sales_credit_note_path(cn)

      page = Nokogiri::HTML(response.body)
      expect(page.at_css("select[name='credit_note[customer_id]']")).to be_nil
      hidden = page.at_css("input[type='hidden'][name='credit_note[customer_id]']")
      expect(hidden["value"]).to eq(customer.id)
      options = JSON.parse(hidden.ancestors("[data-searchable-select-options]").first["data-searchable-select-options"])
      clinic = options.find { |o| o["value"] == customer.id }
      expect(clinic["label"]).to eq("Clinic")
      expect(clinic["keywords"]).to include("01001234567")
    end

    it "updates a draft's lines and total, keeping it a draft" do
      cn = draft_credit_note
      line = cn.credit_note_lines.first

      patch admin_sales_credit_note_path(cn), params: { credit_note: {
        notes: "Fixed qty",
        credit_note_lines_attributes: { "0" => { id: line.id, ingredient_id: ingredient.id, quantity: "3",
                                                  unit: ingredient.unit, unit_price_pounds: "100" } }
      } }

      expect(response).to redirect_to(admin_sales_credit_note_path(cn))
      cn.reload
      expect(cn.status).to eq("draft")
      expect(cn.notes).to eq("Fixed qty")
      expect(cn.credit_note_lines.count).to eq(1)
      expect(cn.total_cents).to eq(30_000)
    end

    it "can save and confirm in one step" do
      cn = draft_credit_note

      patch admin_sales_credit_note_path(cn), params: { commit_action: "confirm", credit_note: { notes: "ok" } }

      expect(cn.reload.status).to eq("confirmed")
    end

    it "refuses to edit or update a confirmed credit note" do
      cn = draft_credit_note
      Sales::ConfirmCreditNoteService.new(cn, owner).call

      get edit_admin_sales_credit_note_path(cn)
      expect(response).to redirect_to(admin_sales_credit_note_path(cn))
      expect(flash[:alert]).to eq(I18n.t("sales.credit_notes.flash.cannot_edit"))

      patch admin_sales_credit_note_path(cn), params: { credit_note: { notes: "late" } }
      expect(cn.reload.notes).not_to eq("late")
    end
  end
end
