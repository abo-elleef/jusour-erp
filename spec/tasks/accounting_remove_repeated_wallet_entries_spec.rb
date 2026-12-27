# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "accounting:remove_repeated_wallet_entries" do
  before(:all) { Rails.application.load_tasks if Rake::Task.tasks.empty? }

  let(:task) { Rake::Task["accounting:remove_repeated_wallet_entries"] }
  let(:company) { create(:company) }
  let(:user) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }
  let(:drawer) { treasury("Register", "cash_drawer") }
  let(:wallet) { treasury("InstaPay", "mobile_wallet") }
  let(:other_wallet) { treasury("Vodafone", "mobile_wallet") }
  let(:session) do
    CashDrawerSession.create!(company: company, user: user, treasury: drawer, location: location,
                              session_date: Date.current, opening_float_cents: 0, status: "reconciled")
  end

  before do
    task.reenable
    Current.company = company
  end

  def treasury(name, type)
    Treasury.create!(company: company, name: name, treasury_type: type, opening_balance_cents: 0, balance_cents: 0)
  end

  def treasury_row!(to, cents)
    TreasuryTransaction.create!(company: company, treasury: to, user: user, amount_cents: cents, kind: "online_payment",
                                description: "x", occurred_on: Date.current, source_record: session, balance_after_cents: cents)
  end

  def entry!(to, cents)
    Accounting::JournalEntryService.record_online_payment!(treasury: to, amount_cents: cents, user: user, session: session)
    JournalEntry.order(:created_at, :entry_number).last
  end

  it "only lists by default" do
    treasury_row!(wallet, 5_000)
    2.times { entry!(wallet, 5_000) }

    expect { task.invoke }.to output(/to remove: 1 entries, 50\.00/).to_stderr
    expect(JournalEntry.count).to eq(2)
    expect(AuditLogEntry.where(action: "cash_drawer.repeated_wallet_entries_removed")).to be_empty
  end

  it "keeps the first entry of each wallet, removes the rest and logs it" do
    treasury_row!(wallet, 5_000)
    treasury_row!(other_wallet, 5_000)
    first = entry!(wallet, 5_000)
    other = entry!(other_wallet, 5_000)
    2.times { entry!(wallet, 5_000) }

    expect { task.invoke("commit") }.to output(/removed: 2 entries, 100\.00/).to_stderr
    expect(JournalEntry.pluck(:id)).to contain_exactly(first.id, other.id)
    expect(TreasuryTransaction.count).to eq(2)
    expect(AuditLogEntry.where(action: "cash_drawer.repeated_wallet_entries_removed").sole.record_id).to eq(session.id)

    task.reenable
    expect { task.invoke("commit") }.not_to change(JournalEntry, :count)
  end

  it "keeps the entry that matches the treasury when the total changed between counts" do
    treasury_row!(wallet, 7_000)
    entry!(wallet, 5_000)
    current = entry!(wallet, 7_000)

    task.invoke("commit")

    expect(JournalEntry.sole).to eq(current)
  end

  it "leaves a drawer alone when no entry matches the treasury" do
    treasury_row!(wallet, 9_000)
    2.times { entry!(wallet, 5_000) }

    expect { task.invoke("commit") }.to output(/SKIP/).to_stderr
    expect(JournalEntry.count).to eq(2)
  end
end
