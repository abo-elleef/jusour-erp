# frozen_string_literal: true

module Staff
  module Handovers
    # Ticket categories whose new tickets go to this person by default. Left
    # alone, those tickets would open unassigned once they are inactive.
    class TicketCategories < Base
      KEY = "ticket_categories"

      def scope
        TicketCategory.where(default_handler_id: user.id)
      end

      def move!(category, to:, by: nil)
        category.default_handler = to
        category.save!(validate: false)
      end
    end
  end
end
