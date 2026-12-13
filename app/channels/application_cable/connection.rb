module ApplicationCable
  class Connection < ActionCable::Connection::Base
    identified_by :current_user

    def connect
      self.current_user = find_verified_user
    end

    private

    # Devise's hooks (e.g. a deactivated user) log the user out by throwing
    # :warden. Page requests catch that in Warden's middleware, but cable
    # connects run on a worker thread outside it, so catch it here and reject.
    def find_verified_user
      user = catch(:warden) { env["warden"]&.user }
      user.is_a?(User) ? user : reject_unauthorized_connection
    end
  end
end
