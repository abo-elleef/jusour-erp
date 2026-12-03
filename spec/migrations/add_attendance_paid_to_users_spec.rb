# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20261203100000_add_attendance_paid_to_users")

RSpec.describe AddAttendancePaidToUsers do
  let(:company) { create(:company) }

  before { Current.company = company }

  it "turns attendance pay off for owners only" do
    owner = create(:user, :owner, company: company)
    cashier = create(:user, company: company, role: "cashier")

    ActiveRecord::Migration.suppress_messages do
      described_class.new.down
      described_class.new.up
    end
    User.reset_column_information

    expect(owner.reload.attendance_paid?).to be(false)
    expect(cashier.reload.attendance_paid?).to be(true)
  end
end
