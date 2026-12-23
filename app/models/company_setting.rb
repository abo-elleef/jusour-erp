# frozen_string_literal: true

class CompanySetting < ApplicationRecord
  include HasReceiptLogo
  include HasAppIcon
  include HasOnlinePrepTime

  belongs_to :company

  # The print agent token is a secret: never copy it into the audit trail.
  audited associated_with: :company, except: %i[company_id print_agent_token updated_at]

  validates :company, presence: true

  def self.current
    return nil unless Current.company
    where(company_id: Current.company.id).first
  end

  def self.current_or_initialize
    return new unless Current.company
    where(company_id: Current.company.id).first_or_initialize(company: Current.company)
  end
end
