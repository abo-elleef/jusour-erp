# frozen_string_literal: true

module Accounting
  # Options for the party searchable-select: every Supplier, commercial
  # Customer (any other is searched on the server, see #customers), Partner,
  # Loan and active staff User. The type select above this
  # field (shared/_party_picker) already tells the reader what kind they're
  # searching within, so an option doesn't repeat it — the value's own prefix
  # ("Supplier:<id>", "Customer:<id>", ...) is what party-picker filters on.
  class PartyOptions
    SEARCH_LIMIT = 30

    def self.for_select
      new.to_a
    end

    # Any customer by name, phone or old-system code, for the picker's server
    # search (VouchersController#party_search). Merged duplicates are left out
    # by Customer's default scope, deleted ones by `kept`.
    def self.search_customers(query)
      customers_matching(query).map { |c| customer_option(c) }
    end

    # The customers themselves, for a picker with its own option format.
    def self.customers_matching(query)
      query = query.to_s.strip
      return [] if query.length < 2

      like = "%#{Customer.sanitize_sql_like(query)}%"
      Customer.kept.where("customers.name ILIKE :q OR customers.phone ILIKE :q OR " \
                     "customers.phone_secondary ILIKE :q OR customers.legacy_code ILIKE :q", q: like)
              .order(:name).limit(SEARCH_LIMIT)
    end

    # The option for one customer, with its phones and old code as keywords so
    # the box keeps it while the typed text matches them rather than the name.
    def self.customer_option(customer)
      option = { value: "Customer:#{customer.id}", label: customer.display_name }
      hints = [customer.phone, customer.phone_secondary, customer.legacy_code].compact_blank
      option[:keywords] = hints.join(" ") if hints.any?
      option
    end

    # The option for a picked party when the shipped list may not hold it (a
    # regular customer found by the server search), so its name shows again on
    # a form re-rendered after a failed save.
    def self.selected_option(selection)
      type, id = selection.to_s.split(":", 2)
      return unless type == "Customer" && id.present?

      customer = Customer.find_by(id: id)
      customer_option(customer) if customer
    end

    def to_a
      suppliers + customers + partners + loans + shipping_companies + staff
    end

    private

    def suppliers
      Supplier.active.order(:name).map { |s| option(s, s.name) }
    end

    # Commercial customers only, to browse on open. Every customer, regular
    # ones too (a doctor paying on account is usually regular), is found by
    # typing: the picker asks .search_customers on the server, since a
    # restaurant has regular POS customers by the ten thousand.
    def customers
      Customer.kept.where(customer_type: "commercial").order(:name).map { |c| self.class.customer_option(c) }
    end

    def partners
      Partner.active.order(:name).map { |p| option(p, p.name) }
    end

    def loans
      Loan.active.ordered.map { |l| option(l, l.name) }
    end

    def shipping_companies
      ShippingCompany.active.ordered.map { |s| option(s, s.name) }
    end

    def staff
      User.active.order(:name).map { |u| option(u, u.name) }
    end

    def option(record, label)
      { value: "#{record.class.name}:#{record.id}", label: label }
    end
  end
end
