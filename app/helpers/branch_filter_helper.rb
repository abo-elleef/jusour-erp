# frozen_string_literal: true

module BranchFilterHelper
  # Options for a branch filter: everything, only what belongs to no branch,
  # then every location (inactive ones marked, since old records still point
  # at them).
  def branch_filter_options(selected)
    options_for_select(
      [[t("accounting.shared.all_branches"), ""],
       [t("accounting.shared.whole_company_only"), JournalEntry::COMPANY_WIDE]] +
        Location.ordered.map { |l| [l.active? ? l.name : "#{l.name} (#{t('accounting.shared.inactive_branch')})", l.id] },
      selected.to_s
    )
  end
end
