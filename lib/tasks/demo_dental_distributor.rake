# frozen_string_literal: true

# A dental supplies distributor with Arabic sample data, for sales demos and
# landing page screenshots: customers with overdue balances and a credit limit,
# an import shipment with its real cost, orders at each stage, and leads.
#
# LOCAL ONLY — refuses to run in production. Creates a new company; touches no
# other tenant. The password goes to tmp/dental_demo_credentials.txt
# (gitignored), never printed.
#
#   bin/rails demo:dental_distributor
#   DEMO_SLUG=dental-demo-2 bin/rails demo:dental_distributor
namespace :demo do
  desc "Create a local dental distributor demo company (not for production)"
  task dental_distributor: :environment do
    abort "Refusing to run in production." if Rails.env.production?

    slug = ENV.fetch("DEMO_SLUG", "dental-demo")
    abort "A company with slug #{slug} already exists — pass a new DEMO_SLUG." if Company.unscoped.exists?(slug: slug)

    password = "Demo-#{SecureRandom.alphanumeric(12)}"
    today = Date.current

    ActiveRecord::Base.transaction do
      company = Company.create!(name: "النور لمستلزمات الأسنان", slug: slug, business_type: "distribution",
                                locale: "ar", timezone: "Africa/Cairo", currency: "EGP")
      Current.company = company
      owner, rep = [["owner", "أحمد سالم"], ["rep", "منى عادل"]].map do |key, name|
        User.create!(company: company, name: name, email: "#{key}@#{slug}.test", role: "owner",
                     password: password, password_confirmation: password)
      end
      Current.user = owner

      warehouse = Location.create!(company: company, name: "المخزن الرئيسي")
      bank = Treasury.create!(company: company, name: "البنك", treasury_type: "bank",
                              balance_cents: 0, opening_balance_cents: 0)
      category = IngredientCategory.create!(company: company, name: "مستلزمات الأسنان")
      # name => [supplier price, selling price, quantity imported]
      catalogue = { "طقم زراعة" => [1_500, 2_400, 160], "حقنة كومبوزيت" => [300, 450, 600], "قفازات، علبة" => [150, 230, 800] }
      products = catalogue.to_h do |name, (cost, price, _)|
        [name, Ingredient.create!(company: company, ingredient_category: category, name: name, unit: "pieces",
                                  cost_per_unit_cents: cost * 100, selling_price_cents: price * 100)]
      end

      # --- Import: goods 540,000, freight and customs 108,000 (20% more) ------
      supplier = Supplier.create!(company: company, name: "Dental Import GmbH")
      shipment = ImportShipment.create!(company: company, user: owner, location: warehouse, arrival_date: today - 75)
      purchase = VendorInvoice.new(company: company, supplier: supplier, user: owner, location: warehouse,
                                   import_shipment: shipment, invoice_number: "DI-2041",
                                   invoice_date: today - 80, received_on: today - 75)
      catalogue.each do |name, (cost, _, quantity)|
        purchase.vendor_invoice_lines.build(ingredient: products[name], quantity: quantity,
                                            line_total_cents: quantity * cost * 100, expires_on: today + 540)
      end
      Inventory::ReceiveVendorInvoiceService.new(purchase, owner).call
      { "freight" => 63_000, "customs" => 45_000 }.each do |type, pounds|
        shipment.shipment_costs.create!(user: owner, cost_type: type, amount_cents: pounds * 100, incurred_on: today - 75)
      end
      Inventory::AllocateLandedCostService.new(shipment.reload).finalize!

      # --- Customers who buy on credit ----------------------------------------
      customers = { noor: ["عيادة النور للأسنان", 25_000], smile: ["مركز سمايل", 40_000], hany: ["عيادة د. هاني", 20_000],
                    nile: ["مركز النيل للأسنان", 60_000], delta: ["عيادات الدلتا", 50_000] }
                  .each_with_index.to_h do |(key, (name, limit)), i|
        [key, Customer.create!(company: company, name: name, customer_type: "commercial", phone: "0100000010#{i}",
                               assigned_user: rep, credit_terms_days: 30, credit_hard_limit_cents: limit * 100)]
      end
      sell = lambda do |customer, days_ago, lines, **attrs|
        invoice = CustomerInvoice.new(company: company, customer: customer.reload, user: rep, salesperson: rep,
                                      location: warehouse, invoice_date: today - days_ago,
                                      payment_method: "on_account", fulfillment_method: "pickup", **attrs)
        lines.each { |name, quantity| invoice.customer_invoice_lines.build(ingredient: products[name], quantity: quantity, unit: "pieces") }
        invoice.save!
        Sales::ConfirmCustomerInvoiceService.new(invoice, owner).call
        invoice
      end
      pay = lambda do |customer, days_ago, pounds|
        Sales::RecordCustomerPaymentService.new(customer: customer.reload, treasury: bank, amount_cents: pounds * 100,
                                                user: owner, payment_date: today - days_ago).call
      end

      sell.call(customers[:noor], 75, { "طقم زراعة" => 6, "حقنة كومبوزيت" => 16 })
      pay.call(customers[:noor], 60, 9_000)
      sell.call(customers[:noor], 20, { "قفازات، علبة" => 30 })
      sell.call(customers[:smile], 42, { "طقم زراعة" => 4, "قفازات، علبة" => 20 })
      pay.call(customers[:smile], 15, 5_000)
      sell.call(customers[:hany], 12, { "حقنة كومبوزيت" => 14 })
      sell.call(customers[:nile], 68, { "طقم زراعة" => 12 })
      pay.call(customers[:nile], 30, 18_000)
      sell.call(customers[:nile], 5, { "حقنة كومبوزيت" => 20, "قفازات، علبة" => 25 })
      sell.call(customers[:delta], 3, { "طقم زراعة" => 8 })

      # --- Orders on their way --------------------------------------------------
      courier = ShippingCompany.create!(company: company, name: "شركة شحن")
      delivery = { payment_method: "cash_on_delivery", fulfillment_method: "delivery", shipping_company: courier }
      sell.call(customers[:hany], 0, { "قفازات، علبة" => 12 }, **delivery)
      shipped = sell.call(customers[:smile], 1, { "حقنة كومبوزيت" => 10 }, **delivery)
      Sales::DispatchCustomerInvoiceService.new(shipped, owner).call

      # --- Leads ----------------------------------------------------------------
      [["عيادة الشروق", "new"], ["مركز ابتسامة", "contacted"], ["عيادة د. سارة", "qualified"],
       ["مجمع الحياة الطبي", "proposal_sent"], ["عيادات المعادي", "negotiation"]].each_with_index do |(name, stage), i|
        Lead.create!(company: company, name: name, phone: "0120000010#{i}", stage: stage, source: Lead::SOURCES[i % 4],
                     next_follow_up_at: today + i, created_by: owner, assigned_user: rep)
      end
    ensure
      Current.user = nil
    end

    path = Rails.root.join("tmp/dental_demo_credentials.txt")
    File.write(path, "Dental distributor demo — #{slug} (local only)\nowner@#{slug}.test\n#{password}\n")
    File.chmod(0o600, path)
    puts "Demo company ready: #{slug}. Login written to #{path}"
  end
end
