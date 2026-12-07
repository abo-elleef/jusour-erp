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

  describe "assigned cash drawer" do
    def wallet(company)
      Treasury.unscoped.create!(company: company, name: "Wallet #{SecureRandom.hex(3)}",
                                treasury_type: "mobile_wallet", active: true,
                                opening_balance_cents: 0, balance_cents: 0)
    end

    context "in a restaurant" do
      let(:company) { create(:company, business_type: "restaurant") }

      before { Current.company = company }

      it "refuses a treasury that is not a cash drawer" do
        user = create(:user, company: company, role: "cashier")
        user.assigned_treasury = wallet(company)
        expect(user).not_to be_valid
        expect(user.errors.details[:assigned_treasury_id]).to include(error: :must_be_cash_drawer)
      end

      it "requires a drawer on update" do
        user = create(:user, company: company, role: "cashier")
        user.assigned_treasury = nil
        expect(user).not_to be_valid
      end
    end

    context "in a distribution company" do
      let(:company) { create(:company, business_type: "distribution") }

      before { Current.company = company }

      it "lets a user whose drawer became a wallet change their password" do
        user = create(:user, company: company, role: "cashier", password: "Old-pass-1", password_confirmation: "Old-pass-1")
        user.assigned_treasury.update!(treasury_type: "mobile_wallet")

        expect(user.reload.update_with_password(current_password: "Old-pass-1",
                                                password: "New-pass-2", password_confirmation: "New-pass-2")).to be(true)
        expect(user.reload.valid_password?("New-pass-2")).to be(true)
      end

      it "does not require a drawer" do
        user = create(:user, company: company, role: "cashier")
        user.assigned_treasury = nil
        expect(user).to be_valid
      end

      it "still refuses another company's treasury" do
        user = create(:user, company: company, role: "cashier")
        user.assigned_treasury = wallet(create(:company))
        expect(user).not_to be_valid
        expect(user.errors.details[:assigned_treasury_id]).to include(error: :must_be_same_company)
      end
    end
  end
end
