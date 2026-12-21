# frozen_string_literal: true

module InstalledAppHelper
  def installed_app
    @installed_app ||= InstalledApp.new(Current.company)
  end
end
