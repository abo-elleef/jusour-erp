# frozen_string_literal: true

module MenuAppHelper
  # The app of the branch this page belongs to, or nil when it has none.
  def menu_app
    return @menu_app if defined?(@menu_app)

    app = MenuApp.new(@location) if @location
    @menu_app = (app if app&.available?)
  end
end
