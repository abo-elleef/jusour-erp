# frozen_string_literal: true

require "rails_helper"

RSpec.describe "A restaurant's own domain for its public menu", type: :request do
  let(:company) { create(:company, name: "Crispy House", slug: "crispy", menu_domain: "www.crispy-house.com") }
  let!(:branch) { online_branch(company).tap { |location| location.update!(name: "Maadi", slug: "maadi") } }

  before do
    Current.company = company
    host! "www.crispy-house.com"
  end

  def add_branch(name)
    create(:location, company: company, name: name, slug: name.downcase, location_type: "branch", active: true,
      public_menu_enabled: true)
  end

  it "opens the only branch's menu from the bare domain, keeping the visit tag" do
    get "/?src=qr"
    follow_redirect!
    expect(response).to redirect_to("http://www.crispy-house.com/m/crispy/maadi?src=qr")

    follow_redirect!
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Crispy House")
  end

  it "lists the branches when there are several" do
    add_branch("Zamalek")

    get "/"
    follow_redirect!

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Maadi", "Zamalek")
  end

  it "opens a branch from its short address" do
    add_branch("Zamalek")

    get "/zamalek?src=qr"

    expect(response).to redirect_to("http://www.crispy-house.com/m/crispy/zamalek?src=qr")
  end

  it "ends on the menu for a branch that does not exist" do
    get "/gone"
    3.times { follow_redirect! if response.redirect? }

    expect(response).to have_http_status(:ok)
    expect(request.path).to eq("/m/crispy/maadi")
  end

  it "never redirects to another host from the query" do
    get "/?host=evil.example&src=qr"

    expect(response).to redirect_to("http://www.crispy-house.com/m/crispy/?src=qr")
  end

  it "answers the pages the menu needs" do
    get menu_app_manifest_path(location_id: branch.id)
    expect(request.path_parameters[:controller]).to eq("public/installed_apps")

    get public_customer_sign_in_path(company_slug: "crispy")
    expect(request.path_parameters[:controller]).to eq("public/customer_sign_ins")

    post public_online_order_quote_path(company_slug: "crispy", location_slug: "maadi"), params: {}, as: :json
    expect(request.path_parameters[:controller]).to eq("public/online_orders")
  end

  it "does not expose the app's own pages or another restaurant's menu" do
    other = create(:company, slug: "crispy-two")

    ["/users/sign_in", "/admin/orders", "/super_admin/auth/sign_in", "/s/crispy", "/m/#{other.slug}", "/receipts/x"].each do |path|
      get path
      expect(response).to have_http_status(:not_found), path
    end
    get "/admin"
    expect(response).to redirect_to("http://www.crispy-house.com/m/crispy/admin")
  end

  it "404s while the company is switched off" do
    company.update!(active: false)

    get "/"
    follow_redirect!
    expect(response).to have_http_status(:not_found)
  end

  it "leaves the usual address and unconnected domains alone" do
    host! "localhost"
    get public_menu_path(company_slug: "crispy", location_slug: "maadi")
    expect(response).to have_http_status(:ok)

    host! "www.someone-else.com"
    get "/users/sign_in"
    expect(response).to have_http_status(:ok)
  end
end
