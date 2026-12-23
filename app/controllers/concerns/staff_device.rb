# frozen_string_literal: true

# Marks a browser that has signed in, so that opening "/" (which installed
# staff apps do) or signing out leads to the sign-in page, not to marketing.
module StaffDevice
  extend ActiveSupport::Concern

  COOKIE = :staff_device

  private

  def remember_staff_device
    cookies.permanent[COOKIE] = { value: "1", httponly: true, same_site: :lax }
  end

  def staff_device?
    cookies[COOKIE].present?
  end
end
