# frozen_string_literal: true

module Users
  class SessionsController < Devise::SessionsController
    include StaffDevice

    layout "devise"

    # A fresh sign-in is never an impersonation; drop any leftover flag.
    def create
      session.delete(:impersonating)
      super { remember_staff_device }
    end

    def destroy
      remember_staff_device
      super
    end
  end
end
