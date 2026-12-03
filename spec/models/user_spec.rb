require 'rails_helper'

RSpec.describe User, type: :model do
  describe "#attendance_paid?" do
    let(:company) { create(:company) }

    before { Current.company = company }

    it "is on by default whatever the role" do
      expect(create(:user, company: company, role: "cashier").attendance_paid?).to be(true)
      expect(create(:user, :owner, company: company).attendance_paid?).to be(true)
    end

    it "keeps a fixed salary setting for an owner too" do
      owner = create(:user, :owner, company: company)
      owner.update!(attendance_paid: false)
      expect(owner.reload.attendance_paid?).to be(false)
    end
  end
end
