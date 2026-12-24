# frozen_string_literal: true

# The public menu's visitor id: one random id per browser and company, kept in a
# signed cookie for a year from the last visit. Nothing about the person is in it.
module MenuVisitor
  extend ActiveSupport::Concern

  MENU_VISITOR_COOKIE = :menu_visitor

  private

  # Signed-in staff looking at the menu are not customers and are not counted.
  # Counting must never get in a customer's way, so a failure is only reported.
  def record_menu_visit(location, step:, source: "direct")
    return if user_signed_in?

    MenuVisits::Recorder.call(location: location, visitor_id: menu_visitor_id, step: step, source: source,
                              user_agent: request.user_agent)
  rescue StandardError => e
    Rails.logger.error("[menu_visits] #{e.class}: #{e.message}")
    Rails.error.report(e, handled: true)
    nil
  end

  # What the visitor chose, touched or was refused at the checkout. Only for a
  # browser that is already counted.
  def record_menu_checkout(location, **details)
    return if user_signed_in? || cookies.signed[MENU_VISITOR_COOKIE].blank?

    MenuVisits::CheckoutRecorder.call(location: location, visitor_id: menu_visitor_id, **details)
  rescue StandardError => e
    Rails.logger.error("[menu_visits] #{e.class}: #{e.message}")
    Rails.error.report(e, handled: true)
    nil
  end

  def menu_visitor_id
    id = cookies.signed[MENU_VISITOR_COOKIE].presence || SecureRandom.uuid
    # The path keeps each company's visitors apart on the shared address.
    cookies.signed[MENU_VISITOR_COOKIE] = {
      value: id, expires: 1.year, httponly: true, same_site: :lax, secure: request.ssl?,
      path: "/m/#{@company.slug}"
    }
    id
  end
end
