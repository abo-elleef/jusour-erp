# frozen_string_literal: true

require "rails_helper"

RSpec.describe Training::FullCompanyCopy do
  let(:source) { create(:company, slug: "source-co", name: "Source Co") }
  let(:bystander) { create(:company, slug: "other-co", name: "Other Co") }
  let(:now) { Time.current }

  # Fixtures go in with insert! (no callbacks) so the spec pins the copy's own
  # behaviour, not each model's validations.
  let!(:data) do
    Current.company = source
    location = create(:location, company: source, name: "Store")
    owner = create(:user, :owner, company: source, email: "emara@source.test", name: "Emara")
    rep = create(:user, company: source, email: "sara@source.test", name: "Sara")
    rep.update_columns(payroll_access_token: "secret-token-1")
    safe = Treasury.create!(company: source, name: "Safe", treasury_type: "safe", balance_cents: 12_345)
    customer = Customer.create!(company: source, name: "Real Customer", phone: "01000000000",
      assigned_user_id: rep.id)
    ingredient = create(:ingredient, company: source, name: "Composite")

    invoice_id = SecureRandom.uuid
    CustomerInvoice.insert!({ id: invoice_id, company_id: source.id, customer_id: customer.id, user_id: rep.id,
      location_id: location.id, invoice_number: "INV-1", invoice_date: Date.current, total_cents: 5_000,
      created_at: now, updated_at: now })
    CustomerInvoiceLine.insert!({ customer_invoice_id: invoice_id, ingredient_id: ingredient.id, quantity: 2,
      created_at: now, updated_at: now })

    entry_id = SecureRandom.uuid
    JournalEntry.insert!({ id: entry_id, company_id: source.id, created_by_id: owner.id, entry_number: "JE-1",
      date: Date.current, description: "Original", created_at: now, updated_at: now })
    JournalEntry.insert!({ company_id: source.id, created_by_id: owner.id, entry_number: "JE-2",
      date: Date.current, description: "Reversal", reversal_of_id: entry_id, created_at: now, updated_at: now })
    JournalEntryLine.insert!({ journal_entry_id: entry_id, account_code: 1000, account_name: "Safe",
      account_type: "asset", treasury_id: safe.id, created_at: now, updated_at: now })

    Storefront.insert!({ company_id: source.id, enabled: true, subdomain: "source", custom_domain: "www.source.com",
      created_at: now, updated_at: now })
    AccountingIntegration.insert!({ company_id: source.id, provider: "secret", created_at: now, updated_at: now })

    create(:user, company: bystander, email: "someone@other.test")
    { owner: owner, rep: rep, customer: customer, invoice_id: invoice_id, entry_id: entry_id }
  end

  after { Current.reset }

  def copy(**overrides)
    described_class.call(**{ source_slug: "source-co", slug: "source-training",
                             email_domain: "source.training", password: "Train-12345" }.merge(overrides))
  end

  def fingerprint(company)
    tables = %w[users customers customer_invoices journal_entries treasuries storefronts accounting_integrations]
    tables.to_h do |t|
      [t, ActiveRecord::Base.connection.select_values("SELECT x::text FROM #{t} x WHERE company_id = '#{company.id}' ORDER BY id")]
    end
  end

  it "leaves the menu domain with the source" do
    source.update!(menu_domain: "www.source-menu.com")

    expect(copy.company.menu_domain).to be_nil
    expect(source.reload.menu_domain).to eq("www.source-menu.com")
  end

  it "copies people and history into a new company, pointing only at the copies" do
    before_source = fingerprint(source)
    before_other = fingerprint(bystander)

    result = copy
    target = result.company

    expect(target.slug).to eq("source-training")
    expect(result.emails).to eq(%w[emara@source.training sara@source.training])

    invoice = CustomerInvoice.unscoped.find_by!(company_id: target.id)
    expect(invoice.id).not_to eq(data[:invoice_id])
    expect(invoice.total_cents).to eq(5_000)
    expect(Customer.unscoped.find(invoice.customer_id).company_id).to eq(target.id)
    expect(User.unscoped.find(invoice.user_id).email).to eq("sara@source.training")
    expect(Location.unscoped.find(invoice.location_id).company_id).to eq(target.id)
    line = CustomerInvoiceLine.unscoped.find_by!(customer_invoice_id: invoice.id)
    expect(Ingredient.unscoped.find(line.ingredient_id).company_id).to eq(target.id)

    customer = Customer.unscoped.find_by!(company_id: target.id)
    expect(User.unscoped.find(customer.assigned_user_id).company_id).to eq(target.id)

    reversal = JournalEntry.unscoped.find_by!(company_id: target.id, entry_number: "JE-2")
    original = JournalEntry.unscoped.find(reversal.reversal_of_id)
    expect(original.company_id).to eq(target.id)
    expect(JournalEntryLine.unscoped.where(journal_entry_id: original.id).count).to eq(1)
    expect(Treasury.unscoped.find_by!(company_id: target.id, name: "Safe").balance_cents).to eq(12_345)

    # Source and every other company are untouched.
    expect(fingerprint(source)).to eq(before_source)
    expect(fingerprint(bystander)).to eq(before_other)
  end

  it "gives every user the shared password and fresh tokens" do
    target = copy.company
    users = User.unscoped.where(company_id: target.id)

    expect(users).to all(satisfy { |u| u.valid_password?("Train-12345") })
    expect(users.map(&:payroll_access_token)).not_to include("secret-token-1")
    expect(data[:rep].reload.payroll_access_token).to eq("secret-token-1")
    expect(data[:owner].reload.valid_password?("password123")).to be(true)
  end

  it "leaves out credentials and never takes over the source's storefront" do
    target = copy.company

    expect(AccountingIntegration.unscoped.where(company_id: target.id)).to be_empty
    storefront = Storefront.unscoped.find_by!(company_id: target.id)
    expect(storefront).to have_attributes(enabled: false, subdomain: nil, custom_domain: nil)
    expect(Storefront.unscoped.find_by!(company_id: source.id)).to have_attributes(subdomain: "source", enabled: true)
  end

  describe "validation" do
    it "refuses an existing slug" do
      expect { copy(slug: "other-co") }.to raise_error(ArgumentError, /already exists/)
    end

    it "refuses the source's own email domain" do
      expect { copy(email_domain: "source.test") }.to raise_error(ArgumentError, /source's own domain/)
    end

    it "refuses when a training email is already taken" do
      create(:user, company: bystander, email: "sara@source.training")
      expect { copy }.to raise_error(ArgumentError, /already in use/)
      expect(Company.unscoped.exists?(slug: "source-training")).to be(false)
    end
  end
end
