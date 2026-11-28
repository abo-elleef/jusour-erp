# frozen_string_literal: true

module Staff
  module Handovers
    # Leads still being chased. Converted and lost leads are history and stay
    # with the person who worked them.
    class OpenLeads < Base
      KEY = "open_leads"

      def scope
        Lead.open_leads.where(assigned_user_id: user.id)
      end

      def move!(lead, to:, by:)
        lead.reassign!(to: to, by: by, validate: false)
      end

      def path(helpers)
        helpers.admin_sales_leads_path(assigned_user_id: user.id)
      end
    end
  end
end
