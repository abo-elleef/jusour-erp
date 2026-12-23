# frozen_string_literal: true

require "rails_helper"

RSpec.describe Customers::Merge do
  let(:company) { create(:company, feature_overrides: { "ar_credit_sales" => true }) }
  let(:owner) { create(:user, company: company) }
  let(:saif) { create(:user, company: company) }
  let(:sara) { create(:user, company: company) }
  let(:location) { create(:location, company: company) }

  before { Current.company = company }

  # Old imported customers may have no phone, which a new save would refuse.
  def customer(**attrs)
    build(:customer, company: company, email: nil, **attrs).tap { |c| c.save!(validate: false) }
  end

  def sale(customer, on)
    CustomerInvoice.create!(company: company, customer: customer, user: owner, location: location, invoice_date: on)
                   .tap { |invoice| invoice.update_columns(status: "historical") }
  end

  # The old Sky Soft record has the smaller code but no phone; the newer one
  # carries the phone and the latest sale.
  let!(:old) { customer(name: "نبيل صادق توفيلس", legacy_code: "100", assigned_user: saif, total_spent_cents: 500) }
  let!(:dup) do
    customer(name: "نبيل صادق توفيلس1", legacy_code: "1106", phone: "01222371415", assigned_user: sara,
             next_follow_up_at: Date.current + 5, total_spent_cents: 700)
  end

  it "moves invoices, phone and history to the survivor and retires the duplicate" do
    sale(old, Date.current - 400)
    newest = sale(dup, Date.current - 20)
    dup.addresses.create!(address: "أسوان، إدفو")

    described_class.new(survivor: old, duplicates: [dup], by: owner).call

    old.reload
    expect(old.customer_invoices.count).to eq(2)
    expect(newest.reload.customer_id).to eq(old.id)
    expect(old.phone).to eq("01222371415")
    expect(old.addresses.map(&:address)).to eq(["أسوان، إدفو"])
    expect(old.total_spent_cents).to eq(1200)
    # The rep of the latest sale keeps the customer, with their follow-up date.
    expect(old.assigned_user).to eq(sara)
    expect(old.next_follow_up_at).to eq(Date.current + 5)
    expect(old.customer_activities.where(activity_type: "customer_merge").count).to eq(1)

    retired = Customer.including_merged.find(dup.id)
    expect(retired.merged_into).to eq(old)
    expect(retired.merged_by).to eq(owner)
    expect(retired.phone).to be_nil
    expect(retired.assigned_user_id).to be_nil
    expect(retired.next_follow_up_at).to be_nil
  end

  it "keeps a follow-up date when the latest buyer had none" do
    sale(old, Date.current - 10)
    sale(dup, Date.current - 300)

    described_class.new(survivor: old, duplicates: [dup], by: owner).call

    expect(old.reload.assigned_user).to eq(saif)
    expect(old.next_follow_up_at).to eq(Date.current + 5)
  end

  it "hides the duplicate from customer lists but finds the survivor by the old code" do
    described_class.new(survivor: old, duplicates: [dup], by: owner).call

    expect(Customer.where(id: dup.id)).to be_empty
    expect(Customer.find_by_legacy_code("1106")).to eq(old)
    expect(Customer.find_by_legacy_code("100")).to eq(old)
  end

  it "moves the AR account when only the duplicate has one" do
    treasury = Treasury.unscoped.create!(company: company, name: "AR — نبيل", treasury_type: "customer_ar",
                                         customer_id: dup.id)
    dup.update_columns(treasury_id: treasury.id)

    described_class.new(survivor: old, duplicates: [dup], by: owner).call

    expect(old.reload.treasury_id).to eq(treasury.id)
    expect(treasury.reload.customer_id).to eq(old.id)
  end

  it "refuses when both customers have an AR account and changes nothing" do
    [old, dup].each do |c|
      t = Treasury.unscoped.create!(company: company, name: "AR #{c.legacy_code}", treasury_type: "customer_ar",
                                    customer_id: c.id)
      c.update_columns(treasury_id: t.id)
    end
    sale(dup, Date.current)

    expect { described_class.new(survivor: old, duplicates: [dup], by: owner).call }
      .to raise_error(described_class::Error)
    expect(Customer.find(dup.id).customer_invoices.count).to eq(1)
  end

  it "refuses to merge an already merged customer" do
    described_class.new(survivor: old, duplicates: [dup], by: owner).call
    other = customer(name: "x", legacy_code: "7", phone: "01000000007")

    expect { described_class.new(survivor: other, duplicates: [Customer.including_merged.find(dup.id)], by: owner).call }
      .to raise_error(described_class::Error)
  end

  it "keeps the duplicate's remembered phones signed in, as the survivor" do
    device, = CustomerDevice.start!(customer: dup, phone: "01222371415", user_agent: "iPhone")

    described_class.new(survivor: old, duplicates: [dup], by: owner).call

    expect(device.reload.customer).to eq(old)
  end
end
