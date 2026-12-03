require 'rails_helper'

RSpec.describe User, type: :model do
  describe "#attendance_paid?" do
    let(:company) { create(:company) }

    before { Current.company = company }

    it "is on by default for staff and off for new owners" do
      expect(create(:user, company: company, role: "cashier").attendance_paid?).to be(true)
      expect(create(:user, :owner, company: company).attendance_paid?).to be(false)
    end

    it "lets an owner be switched to attendance pay" do
      owner = create(:user, :owner, company: company)
      owner.update!(attendance_paid: true)
      expect(owner.reload.attendance_paid?).to be(true)
    end
  end
end
