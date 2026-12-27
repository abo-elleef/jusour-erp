# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "accounting:align_saqr_ledger" do
  before(:all) { Rails.application.load_tasks if Rake::Task.tasks.empty? }

  let(:task) { Rake::Task["accounting:align_saqr_ledger"] }
  let(:company) { create(:company, slug: "saqr") }
  let!(:user) { create(:user, :owner, company: company) }
  let(:corrections) { Accounting::SaqrLedgerAlignment::CORRECTIONS }

  before do
    task.reenable
    Current.company = company
    corrections.each_key do |code|
      type = code >= 2000 ? "supplier_ap" : "safe"
      treasury = Treasury.create!(company: company, name: "T#{code}", treasury_type: type, opening_balance_cents: 0, balance_cents: 700)
      treasury.update_columns(account_code: code)
      TreasuryTransaction.create!(company: company, treasury: treasury, user: user, amount_cents: 700, kind: "adjustment",
                                  description: "x", occurred_on: Date.current, balance_after_cents: 700)
      # The journal holds what the treasury does, less the approved correction.
      journal!(treasury, (type == "supplier_ap" ? -700 : 700) - corrections[code])
    end
  end

  def journal!(treasury, cents)
    side = ->(c) { { debit_cents: [c, 0].max, credit_cents: [-c, 0].max } }
    JournalEntry.create!(
      company: company, created_by: user, entry_type: "auto", date: Date.current, description: "x",
      entry_number: JournalEntry.next_entry_number(company.id),
      lines_attributes: [{ account_code: treasury.account_code, account_name: "x", account_type: "asset", treasury_id: treasury.id, **side.(cents) },
                         { account_code: 3001, account_name: "x", account_type: "equity", **side.(-cents) }]
    )
  end

  it "only checks by default" do
    expect { expect { task.invoke }.to output(/CHECK ONLY: ready to post/).to_stderr }.not_to change(JournalEntry, :count)
  end

  it "closes every difference without touching a treasury, once" do
    state = -> { [Treasury.order(:id).pluck(:id, :balance_cents), TreasuryTransaction.count] }
    before = state.call

    expect { expect { task.invoke("commit") }.to output(/POSTED: all differences closed/).to_stderr }
      .to change(JournalEntry, :count).by(8)

    expect(state.call).to eq(before)
    expect(Accounting::SaqrLedgerAlignment.new(user: user).checks.map(&:difference_cents)).to all(be_zero)
    posted = JournalEntry.where(id: AuditLogEntry.where(action: "journal_entry.ledger_alignment").select(:record_id))
    expect(posted.pluck(:date).tally).to eq(Date.new(2026, 7, 15) => 1, Date.current => 7)
    expect(JournalEntryLine.where(journal_entry: posted, account_code: 3000).sole).to have_attributes(credit_cents: 38_229_241, account_type: "equity")

    task.reenable
    expect { expect { task.invoke("commit") }.to output(/ALREADY POSTED/).to_stderr }.not_to change(JournalEntry, :count)
  end

  it "posts nothing when a difference is not the approved one" do
    journal!(Treasury.find_by!(account_code: 2016), 100)

    expect { expect { task.invoke("commit") }.to raise_error(SystemExit).and output(/STOPPED/).to_stderr }
      .not_to change(JournalEntry, :count)
  end
end
