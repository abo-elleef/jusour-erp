# frozen_string_literal: true

# One branch (or warehouse) an Expense or Income belongs to. Empty means the
# whole company.
#
# The branch is copied onto the journal entry the record posts (see
# Accounting::JournalEntryService#create!), and every branch report reads it
# from there, so a branch's figures and the company's are the same rows grouped
# two ways and always add up.
module BranchAssignable
  extend ActiveSupport::Concern

  included do
    belongs_to :location, optional: true

    # A branch filter value: a location id, or JournalEntry::COMPANY_WIDE for
    # the records that belong to no branch.
    scope :for_location, ->(location_id) {
      location_id == JournalEntry::COMPANY_WIDE ? where(location_id: nil) : where(location_id: location_id)
    }

    before_validation :default_location_from_source, on: :create

    validate :location_in_company
    validate :location_required_by_category
  end

  private

  def branch_category
    raise NotImplementedError
  end

  # Documents written for something that already has a branch — a drawer's
  # over/short, a day's cost of sales, an invoice's freight — inherit it, so
  # nobody has to remember to pass it.
  def default_location_from_source
    return if location_id.present? || source_record.nil?

    self.location_id =
      if source_record.is_a?(::Location)
        source_record.id
      elsif source_record.respond_to?(:location_id)
        source_record.location_id
      end
  end

  # Checked unscoped: the tenant scope hides another company's location, so
  # `location` would read nil and let the id through.
  def location_in_company
    return if location_id.blank? || company_id.nil?
    return if ::Location.unscoped.where(id: location_id, company_id: company_id).exists?

    errors.add(:location_id, :invalid)
  end

  # Only for what a person enters: an automatic document must never fail to
  # save because a category setting changed after the fact.
  def location_required_by_category
    return if is_auto_generated? || location_id.present?
    return unless branch_category&.requires_location?

    errors.add(:location_id, :required_by_category)
  end
end
