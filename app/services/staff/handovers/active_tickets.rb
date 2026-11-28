# frozen_string_literal: true

module Staff
  module Handovers
    # Tickets assigned to this person that are not resolved or closed. One
    # notification for the whole handover goes to the successor instead of one
    # per ticket. Tickets they only opened stay theirs as the opener.
    class ActiveTickets < Base
      KEY = "active_tickets"

      def scope
        Ticket.active.where(assigned_user_id: user.id)
      end

      def move!(ticket, to:, by:)
        ticket.reassign!(to: to, by: by, notify: false, validate: false)
      end
    end
  end
end
