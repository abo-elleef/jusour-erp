# frozen_string_literal: true

# Posts the eight approved entries that close SAQR's old differences between the
# journal and the treasuries. Treasury balances do not change.
#
#   bin/rails accounting:align_saqr_ledger            # check only
#   bin/rails "accounting:align_saqr_ledger[commit]"  # post
namespace :accounting do
  desc "Check (or, with commit, post) the approved entries closing SAQR's journal-vs-treasury differences"
  task :align_saqr_ledger, %i[commit] => :environment do |_t, args|
    abort "unknown argument #{args[:commit].inspect}, only commit is accepted" unless [nil, "", "commit"].include?(args[:commit])
    previous_company = Current.company
    fmt = ->(cents) { format("%.2f", cents / 100.0) }

    Current.company = Company.find_by!(slug: ::Accounting::SaqrLedgerAlignment::COMPANY_SLUG)
    service = ::Accounting::SaqrLedgerAlignment.new(user: User.active.where(role: "owner").order(:created_at).first!)

    checks = service.checks
    checks.each do |c|
      warn "#{c.ok? ? 'ok  ' : 'DIFF'} #{c.treasury.account_code} #{c.treasury.name}: " \
           "journal - treasury #{fmt.call(c.difference_cents)}, approved #{fmt.call(c.approved_cents)}"
    end

    if checks.all? { |c| c.difference_cents.zero? }
      warn "", "== ALREADY POSTED: no difference left =="
    elsif !checks.all?(&:ok?)
      abort "\n== STOPPED: the differences are not the approved ones, nothing was posted =="
    elsif args[:commit] == "commit"
      service.post!.each { |e| warn "posted #{e.entry_number} #{e.date} #{fmt.call(e.total_debits_cents)} #{e.description}" }
      warn "", "== POSTED: all differences closed, treasury balances unchanged =="
    else
      warn "", "== CHECK ONLY: ready to post, nothing was changed (pass commit to post) =="
    end
  ensure
    Current.company = previous_company
  end
end
