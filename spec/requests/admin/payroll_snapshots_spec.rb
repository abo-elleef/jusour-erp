# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin payroll snapshots", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:staff) do
    create(:user, company: company, role: "cashier", monthly_salary_cents: 300_000)
  end
  let(:treasury) do
    Treasury.create!(
      company: company,
      name: "Main Safe",
      treasury_type: "safe",
      opening_balance_cents: 500_000,
      balance_cents: 500_000
    )
  end
  let(:payroll_month) { Date.current.beginning_of_month }

  before { Current.company = company }

  describe "POST /admin/users/:user_id/payroll_snapshot" do
    before { sign_in owner }

    it "records payroll for the selected month and debits remaining pay from treasury" do
      expect do
        post admin_user_payroll_snapshot_path(staff, payroll_month: payroll_month.strftime("%Y-%m")),
          params: {
            payroll_snapshot: {
              treasury_id: treasury.id,
              paid_on: payroll_month.end_of_month
            }
          }
      end.to change(PayrollSnapshot, :count).by(1)
        .and change(TreasuryTransaction, :count).by(1)

      snapshot = PayrollSnapshot.last
      expect(snapshot).to have_attributes(
        user: staff,
        base_salary_cents: 300_000,
        net_pay_cents: 300_000,
        remaining_pay_cents: 300_000,
        treasury: treasury,
        finalized_by: owner
      )

      transaction = TreasuryTransaction.last
      expect(transaction).to have_attributes(
        kind: "staff_payment",
        amount_cents: -300_000,
        source_record: snapshot.payout_voucher
      )
      expect(treasury.reload.balance_cents).to eq(200_000)
      expect(response).to redirect_to(admin_user_path(staff, payroll_month: payroll_month.strftime("%Y-%m")))
    end

    it "pays out only what is still owed when they were already paid during the month" do
      Accounting::RecordVoucherService.new(
        direction: Voucher::PAYMENT,
        treasury: treasury,
        user: owner,
        amount_cents: 100_000,
        voucher_date: payroll_month.change(day: 10),
        party_type: "User",
        party_id: staff.id
      ).call

      expect(treasury.reload.balance_cents).to eq(400_000)

      post admin_user_payroll_snapshot_path(staff, payroll_month: payroll_month.strftime("%Y-%m")),
        params: {
          payroll_snapshot: {
            treasury_id: treasury.id,
            paid_on: payroll_month.end_of_month
          }
        }

      snapshot = PayrollSnapshot.last
      expect(snapshot.remaining_pay_cents).to eq(200_000)
      expect(treasury.reload.balance_cents).to eq(200_000)
      expect(snapshot.payout_voucher.amount_cents).to eq(200_000)
      expect(staff.staff_balance_cents).to eq(0)
    end

    it "keeps recorded payroll after salary changes" do
      post admin_user_payroll_snapshot_path(staff, payroll_month: payroll_month.strftime("%Y-%m")),
        params: {
          payroll_snapshot: {
            treasury_id: treasury.id,
            paid_on: payroll_month.end_of_month
          }
        }
      staff.update!(monthly_salary_cents: 450_000)

      get_user_tab(staff, "payroll", payroll_month: payroll_month.strftime("%Y-%m"))

      snapshot = PayrollSnapshot.find_by!(user: staff, payroll_month: payroll_month)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(
        I18n.t(
          "staff.payroll.recorded_on",
          date: I18n.l(snapshot.finalized_at.to_date, format: :long),
          name: owner.name
        )
      )
      expect(snapshot.net_pay_cents).to eq(300_000)
    end
  end

  describe "DELETE /admin/users/:user_id/payroll_snapshot" do
    before { sign_in owner }

    it "removes a recorded payroll snapshot and restores treasury balance" do
      post admin_user_payroll_snapshot_path(staff, payroll_month: payroll_month.strftime("%Y-%m")),
        params: {
          payroll_snapshot: {
            treasury_id: treasury.id,
            paid_on: payroll_month.end_of_month
          }
        }

      expect(treasury.reload.balance_cents).to eq(200_000)

      expect do
        delete admin_user_payroll_snapshot_path(staff, payroll_month: payroll_month.strftime("%Y-%m"))
      end.to change(PayrollSnapshot, :count).by(-1)
        .and change(TreasuryTransaction, :count).by(-1)

      expect(treasury.reload.balance_cents).to eq(500_000)
      expect(response).to redirect_to(admin_user_path(staff, payroll_month: payroll_month.strftime("%Y-%m")))
      follow_redirect!

      expect(response).to have_http_status(:ok)
      expect(PayrollSnapshot.find_by(user: staff, payroll_month: payroll_month)).to be_nil
    end

    it "also removes the journal entry, not just the treasury transaction" do
      post admin_user_payroll_snapshot_path(staff, payroll_month: payroll_month.strftime("%Y-%m")),
        params: {
          payroll_snapshot: {
            treasury_id: treasury.id,
            paid_on: payroll_month.end_of_month
          }
        }
      snapshot = PayrollSnapshot.last
      expect(JournalEntry.for_source(snapshot)).to be_present

      expect do
        delete admin_user_payroll_snapshot_path(staff, payroll_month: payroll_month.strftime("%Y-%m"))
      end.to change { JournalEntry.unscoped.where(source_record_type: "PayrollSnapshot", source_record_id: snapshot.id).count }.to(0)
    end

    it "returns to monthly payroll when requested" do
      post admin_user_payroll_snapshot_path(staff, payroll_month: payroll_month.strftime("%Y-%m")),
        params: {
          payroll_snapshot: {
            treasury_id: treasury.id,
            paid_on: payroll_month.end_of_month
          }
        }

      delete admin_user_payroll_snapshot_path(
        staff,
        payroll_month: payroll_month.strftime("%Y-%m"),
        return_to: "monthly_payroll"
      )

      expect(response).to redirect_to(admin_accounting_monthly_payroll_path(payroll_month: payroll_month.strftime("%Y-%m")))
    end
  end

  describe "POST /admin/accounting/monthly_payroll/finalize_all" do
    before { sign_in owner }

    it "records payroll for all pending staff and debits treasuries" do
      # Fixed salary: no attendance needed, so nothing holds them back.
      staff.update!(attendance_paid: false)
      second_staff = create(:user, company: company, role: "kitchen", monthly_salary_cents: 200_000,
                                   attendance_paid: false)

      expect do
        post admin_accounting_monthly_payroll_finalize_all_path(payroll_month: payroll_month.strftime("%Y-%m")),
          params: {
            payroll_snapshot: {
              treasury_id: treasury.id,
              paid_on: payroll_month.end_of_month
            }
          }
      end.to change(PayrollSnapshot, :count).by(2)
        .and change(TreasuryTransaction.where(kind: "staff_payment"), :count).by(2)

      expect(response).to redirect_to(admin_accounting_monthly_payroll_path(payroll_month: payroll_month.strftime("%Y-%m")))
      expect(PayrollSnapshot.pluck(:user_id)).to contain_exactly(staff.id, second_staff.id)
      expect(treasury.reload.balance_cents).to eq(0)
    end

    it "leaves out staff with red review flags and lands on the review list" do
      staff.update!(attendance_paid: false)
      no_attendance = create(:user, company: company, role: "kitchen", monthly_salary_cents: 200_000)

      expect do
        post admin_accounting_monthly_payroll_finalize_all_path(payroll_month: payroll_month.strftime("%Y-%m")),
          params: { payroll_snapshot: { treasury_id: "", paid_on: payroll_month.end_of_month } }
      end.to change(PayrollSnapshot, :count).by(1)

      expect(PayrollSnapshot.pluck(:user_id)).to eq([staff.id])
      expect(PayrollSnapshot.where(user: no_attendance)).to be_empty
      expect(response).to redirect_to(admin_accounting_monthly_payroll_path(payroll_month: payroll_month.strftime("%Y-%m"), review: "1"))
      expect(flash[:notice]).to include(I18n.t("flash.payroll_snapshot.bulk_held_back", count: 1))
    end

    it "records nothing when every pending employee is red-flagged" do
      staff # attendance-paid, no attendance marked

      expect do
        post admin_accounting_monthly_payroll_finalize_all_path(payroll_month: payroll_month.strftime("%Y-%m")),
          params: { payroll_snapshot: { treasury_id: "", paid_on: payroll_month.end_of_month } }
      end.not_to change(PayrollSnapshot, :count)

      expect(flash[:notice]).to eq(I18n.t("flash.payroll_snapshot.bulk_held_back", count: 1))
    end
  end

  describe "GET monthly payroll, Record all button" do
    before { sign_in owner }

    it "counts only rows without red flags and explains the rest" do
      staff.update!(attendance_paid: false)
      create(:user, company: company, role: "kitchen", monthly_salary_cents: 200_000)

      get admin_accounting_monthly_payroll_path(payroll_month: payroll_month.strftime("%Y-%m"))

      expect(response.body).to include(I18n.t("accounting.monthly_payroll.record_all_count", count: 1))
      expect(response.body).to include(I18n.t("accounting.monthly_payroll.review.held_back_hint", count: 1))
    end
  end
end
