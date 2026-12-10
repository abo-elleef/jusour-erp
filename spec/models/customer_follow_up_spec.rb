# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Customer follow-up dates" do
  include ActiveSupport::Testing::TimeHelpers

  let(:company) { create(:company, feature_overrides: { "ar_credit_sales" => true }) }
  let(:rep) { create(:user, company: company) }
  let(:location) { create(:location, company: company) }
  let(:customer) { create(:customer, company: company, assigned_user: rep, email: nil, phone: "01011111111") }

  # Sunday 2027-01-03: +30 days is Tuesday 2027-02-02; +5 is Friday 2027-01-08.
  around { |example| travel_to(Date.new(2027, 1, 3)) { example.run } }

  before { Current.company = company }

  def log(**attrs)
    customer.customer_activities.create!(user: rep, activity_type: "call", note: "Called",
                                         occurred_at: Time.current, **attrs)
    customer.reload.next_follow_up_at
  end

  describe "logging a contact" do
    it "moves the date to the contact day plus the cadence (30 days by default)" do
      expect(log).to eq(Date.new(2027, 2, 2))
    end

    it "uses the date the rep picked" do
      expect(log(next_follow_up_on: Date.new(2027, 1, 20))).to eq(Date.new(2027, 1, 20))
    end

    it "never lands an automatic date on a Friday" do
      Setting.set("customer_follow_up_every_days", 5)
      expect(log).to eq(Date.new(2027, 1, 9))
    end

    it "leaves the date alone when the cadence is off" do
      Setting.set("customer_follow_up_every_days", 0)
      customer.update_column(:next_follow_up_at, Date.new(2027, 1, 4))
      expect(log).to eq(Date.new(2027, 1, 4))
    end

    it "keeps the date it set on the activity itself, picked or from the cadence" do
      log(next_follow_up_on: Date.new(2027, 1, 20))
      log
      expect(customer.customer_activities.order(:created_at).pluck(:next_follow_up_on))
        .to eq([Date.new(2027, 1, 20), Date.new(2027, 2, 2)])
    end

    it "is not moved by a ticket entry" do
      entry = customer.customer_activities.create!(activity_type: "ticket_opened", occurred_at: Time.current,
                                                   next_follow_up_on: Date.new(2027, 1, 20))
      expect(customer.reload.next_follow_up_at).to be_nil
      expect(entry.next_follow_up_on).to be_nil
    end
  end

  describe "a confirmed sale" do
    def confirm_invoice(date: Date.current)
      invoice = CustomerInvoice.create!(company: company, customer: customer, user: rep,
                                        location: location, invoice_date: date)
      invoice.update!(status: "confirmed")
      customer.reload.next_follow_up_at
    end

    it "moves the next follow-up to the sale day plus the cadence" do
      customer.update_column(:next_follow_up_at, Date.new(2027, 1, 4))
      expect(confirm_invoice).to eq(Date.new(2027, 2, 2))
    end

    it "keeps a date the rep already set further out" do
      customer.update_column(:next_follow_up_at, Date.new(2027, 3, 1))
      expect(confirm_invoice).to eq(Date.new(2027, 3, 1))
    end
  end

  it "counts today and overdue as due" do
    due = [Date.new(2027, 1, 1), Date.current].map do |date|
      create(:customer, company: company, email: nil, phone: "010#{rand(10**8).to_s.rjust(8, '0')}", next_follow_up_at: date)
    end
    create(:customer, company: company, email: nil, phone: "01099999999", next_follow_up_at: Date.current + 1)

    expect(Customer.due_for_follow_up).to match_array(due)
  end
end
