# frozen_string_literal: true

module SuperAdmin
  # How many sales each company made and what they came to, from the document
  # that company sells with: customer invoices less returns (credit notes) for
  # distribution, orders for everyone else. Summed per table, never across a join with branches or
  # owners, which would count each sale once per branch and owner.
  class CompanySales
    Totals = Data.define(:count, :revenue_cents)
    NONE = Totals.new(count: 0, revenue_cents: 0)

    # { company id => Totals }, with an entry for every company given.
    def self.call(companies)
      distributors, others = companies.partition(&:distribution?)

      # realized = confirmed here or imported from a previous system, the same
      # documents the company's own sales report counts.
      sold = totals(CustomerInvoice.unscoped.realized, distributors)
        .merge(totals(Order.unscoped.where.not(status: %w[draft cancelled]), others))
      returned = totals(CreditNote.unscoped.realized, distributors)

      companies.to_h do |company|
        sales = sold.fetch(company.id, NONE)
        returns = returned.fetch(company.id, NONE)
        [company.id, sales.with(revenue_cents: sales.revenue_cents - returns.revenue_cents)]
      end
    end

    def self.totals(documents, companies)
      documents.where(company_id: companies.map(&:id)).group(:company_id)
        .pluck(:company_id, Arel.sql("COUNT(*)"), Arel.sql("COALESCE(SUM(total_cents), 0)"))
        .to_h { |id, count, cents| [id, Totals.new(count: count, revenue_cents: cents.to_i)] }
    end
    private_class_method :totals
  end
end
