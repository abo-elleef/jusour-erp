# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Stock counts on the profit and loss statement", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:company) { Current.company }
  let(:range)   { { start_date: "2026-09-01", end_date: "2026-09-30" } }

  before { sign_in create(:user, :owner, company: company) }

  def count!(date, cents) = InventorySnapshot.create!(company: company, snapshot_date: date, value_cents: cents)

  def stock
    get profit_loss_admin_accounting_financial_statements_path(range)
    expect(response).to have_http_status(:ok)
    [controller.view_assigns["opening_cents"], controller.view_assigns["closing_cents"]]
  end

  def closing_form = Nokogiri::HTML(response.body).at_css("#closing-stock-form")

  it "leaves stock unchanged when the only count is the opening one" do
    count!("2026-09-01", 921_423_27)

    expect(stock).to eq([921_423_27, 921_423_27])
    # Saving a closing count must not overwrite the opening one.
    expect(closing_form.at_css("input[name=snapshot_date]")["value"]).to eq("2026-09-30")
    expect(closing_form.at_css("input[name=value_cents_input]")["value"]).to be_nil
    expect(response.body).to include(ERB::Util.html_escape(I18n.t("accounting.financial_statements.trading.snapshot_hint")))
  end

  it "takes the last count of the period as closing stock" do
    count!("2026-09-01", 900_00)
    count!("2026-09-30", 700_00)

    expect(stock).to eq([900_00, 700_00])
    expect(closing_form.at_css("input[name=snapshot_date]")["value"]).to eq("2026-09-30")
    expect(closing_form.at_css("input[name=value_cents_input]")["value"]).to eq("700.0")
  end
end
