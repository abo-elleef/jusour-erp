# frozen_string_literal: true

require "rails_helper"

# The receipt voucher's "received from customer" box listed commercial
# customers only, so a regular customer (a doctor) could not be found. Every
# customer is now found by the server search; only commercial ones ship.
RSpec.describe Accounting::PartyOptions do
  let(:company) { Current.company }

  def shipped_customer_labels
    described_class.for_select.select { |o| o[:value].start_with?("Customer:") }.map { |o| o[:label] }
  end

  it "ships commercial customers only, so a restaurant's walk-ins don't load with the form" do
    create(:customer, company: company, name: "Walk In", customer_type: "regular")
    create(:customer, company: company, name: "Clinic Co", customer_type: "commercial")

    expect(shipped_customer_labels).to eq(["Clinic Co"])
  end

  describe ".search_customers" do
    let!(:doctor) do
      create(:customer, company: company, name: "Dr. Mona Regular", customer_type: "regular",
                        phone: "01012345678", phone_secondary: "01198765432")
    end

    it "finds a regular customer by name" do
      expect(described_class.search_customers("mona").map { |o| o[:value] }).to eq(["Customer:#{doctor.id}"])
    end

    it "finds a customer by either phone, and carries the phones as keywords" do
      expect(described_class.search_customers("0119876").first)
        .to include(label: "Dr. Mona Regular", keywords: "01012345678 01198765432")
      expect(described_class.search_customers("0101234").size).to eq(1)
    end

    it "asks for two characters at least" do
      expect(described_class.search_customers("D")).to eq([])
    end
  end

  it "builds the option for a picked customer that wasn't shipped" do
    doctor = create(:customer, company: company, name: "Dr. Picked", customer_type: "regular")
    expect(described_class.selected_option("Customer:#{doctor.id}")).to include(label: "Dr. Picked")
    expect(described_class.selected_option("Supplier:1")).to be_nil
  end
end
