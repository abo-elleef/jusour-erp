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

  it "shows the same profit on the PDF as on the page" do
    count!("2026-09-01", 900_00)
    count!("2026-09-30", 700_00)
    user = User.find_by!(company: company)
    JournalEntry.create!(
      company: company, created_by: user, date: Date.new(2026, 9, 10), description: "Sales, purchases, rent",
      entry_number: "JE-PDF-1",
      lines_attributes: [
        [1201, "Safe", "asset", 7_000_00, 0], [4001, "Sales", "revenue", 0, 10_000_00],
        [5100, "Purchases", "expense", 2_500_00, 0], [5005, "Rent", "expense", 500_00, 0]
      ].map { |code, name, type, debit, credit|
        { account_code: code, account_name: name, account_type: type, debit_cents: debit, credit_cents: credit }
      }
    )
    drawn = []
    allow_any_instance_of(Prawn::Document).to receive(:draw_text!).and_wrap_original do |original, text, options|
      drawn << text
      original.call(text, options)
    end

    get profit_loss_admin_accounting_financial_statements_path(range)
    page = Nokogiri::HTML(response.body).text
    get profit_loss_admin_accounting_financial_statements_path(range.merge(format: :pdf))

    # 10,000 - (900 + 2,500 - 700) = 7,300; less 500 rent = 6,800.
    expect(drawn).to include("(2,700.00)", "7,300.00", "(500.00)", "6,800.00")
    expect(page).to include("7,300.00", "6,800.00")
  end
end
