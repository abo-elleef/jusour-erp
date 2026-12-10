# frozen_string_literal: true

module ContactPhonesHelper
  # A customer or lead form error as the form shows it. A phone already on
  # another customer or lead names that record as a link to its page.
  def contact_error_message(error)
    holder = error.options[:conflict]
    return error.full_message unless holder.is_a?(Customer) || holder.is_a?(Lead)

    key, args = ContactPhones.in_use_message_args(holder, error.options[:phone])
    path = holder.is_a?(Lead) ? admin_sales_lead_path(holder) : admin_customer_path(holder)
    t(key, **args, name: link_to(args[:name], path, class: "font-semibold underline", data: { turbo_frame: "_top" }))
  end
end
