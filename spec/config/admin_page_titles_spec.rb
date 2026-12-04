require "rails_helper"

# Every admin page names itself in the browser tab, so a user with several
# tabs open can tell them apart. Without `content_for :title` the tab falls
# back to a generic controller label. When this fails, add to the new page:
#   <% content_for :title, <the same text as its <h1>> %>
RSpec.describe "Admin page titles" do
  # Pages whose title comes from a shared partial they render.
  let(:title_partials) { [ "admin/inventory/reports/valued/header" ] }

  it "gives every admin page its own browser-tab title" do
    pages = Dir[Rails.root.join("app/views/admin/**/*.html.erb")].reject do |path|
      name = File.basename(path)
      name.start_with?("_") ||          # partials
        name == "tab.html.erb" ||        # lazy Turbo-frame tab bodies, no layout
        path.include?("/mailer/")
    end

    missing = pages.reject do |path|
      source = File.read(path)
      source.match?(/(content_for|provide)[ (]:title/) ||
        title_partials.any? { |partial| source.include?(%(render "#{partial}")) }
    end

    expect(missing.map { |p| p.delete_prefix("#{Rails.root}/") }).to be_empty
  end
end
