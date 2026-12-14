# frozen_string_literal: true

# Every audit row records its company (Day Review reads one company's changes
# for a day by audits.company_id + created_at). The company comes from the
# records themselves first, so console scripts and jobs without Current.company
# still file the row under the right company.
ActiveSupport.on_load(:active_record) do
  require "audited/audit"

  Audited::Audit.class_eval do
    before_create :assign_company_id, if: -> { has_attribute?(:company_id) && company_id.nil? }

    private

    def assign_company_id
      self.company_id =
        if associated_type == "Company"
          associated_id
        else
          [auditable, associated].lazy.filter_map { |record| record.try(:company_id) }.first ||
            (user.try(:company_id) if user_type == "User") ||
            Current.company&.id
        end
    end
  end
end
