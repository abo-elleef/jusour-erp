# frozen_string_literal: true

# Who to put on an audit row we write by hand. In a web request Audited stores a
# lambda, not the user, and saving the lambda itself records its inspect string
# as the user's name. Background jobs store the user directly.
module AuditUser
  def self.current
    stored = Audited.store[:current_user]
    stored.respond_to?(:call) ? stored.call : stored
  end
end
