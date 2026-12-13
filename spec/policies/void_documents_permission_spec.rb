# frozen_string_literal: true

require "rails_helper"

# Voiding a voucher and deleting an expense or income were allowed by role name
# (owner or accountant), so a custom role (Bazzar's shipping) could never be
# given it. They now need accounting:void_documents.
RSpec.describe "accounting:void_documents" do
  let(:company) { Current.company }

  def custom_user(permissions)
    role = Role.create!(company: company, name: "Shipping #{permissions.size}", key: "shipping_#{permissions.size}",
                        permissions: permissions)
    create(:user, company: company, role: "custom", role_id: role.id)
  end

  let(:records) { [Voucher.new, Expense.new, Income.new] }

  def can_void_all?(user)
    records.map { |record| Pundit.policy!(user, record).destroy? }
  end

  it "lets a custom role that has it void vouchers and delete expenses and incomes" do
    user = custom_user(%w[accounting:transactions accounting:void_documents])
    expect(can_void_all?(user)).to eq([true, true, true])
  end

  it "refuses a custom role without it" do
    user = custom_user(%w[accounting:transactions])
    expect(can_void_all?(user)).to eq([false, false, false])
  end

  it "keeps the owner and accountant roles able to, as before" do
    expect(can_void_all?(create(:user, :owner, company: company))).to eq([true, true, true])
    expect(can_void_all?(create(:user, company: company, role: "accountant"))).to eq([true, true, true])
  end

  it "still refuses a voided voucher and an auto-generated expense, whatever the permission" do
    user = custom_user(%w[accounting:transactions accounting:void_documents])
    expect(Pundit.policy!(user, Voucher.new(voided_at: Time.current)).destroy?).to be(false)
    expect(Pundit.policy!(user, Expense.new(is_auto_generated: true)).destroy?).to be(false)
  end
end
