# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin settings payroll day base", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:staff) { create(:user, company: company, monthly_salary_cents: 260_000) }

  before do
    Current.company = company
    sign_in owner
  end

  it "recalculates open months' day-based penalties from the new daily rate" do
    penalty = PayrollAdjustment.create!(user: staff, recorded_by: owner, kind: "penalty", unit_type: "full_day",
                                        payroll_month: Date.current.beginning_of_month)
    expect(penalty.amount_cents).to eq(8_667) # 260_000 / 30

    patch admin_settings_path, params: { payroll_days_base: "26" }

    expect(penalty.reload.amount_cents).to eq(10_000) # 260_000 / 26
  end
end
