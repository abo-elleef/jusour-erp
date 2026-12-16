# frozen_string_literal: true

require "rails_helper"

RSpec.describe ReportsHub do
  let(:arranged) { described_class::GROUPS.values.flatten }

  it "places every report from the accounting and inventory navs" do
    nav_paths = [AccountingNav, InventoryNav].flat_map do |nav|
      nav::GROUPS.find { |group| group[:key] == :reports }[:tabs].map { |tab| tab[:path] }
    end

    expect(nav_paths - arranged).to be_empty
  end

  it "lists each report once, under a real route" do
    expect(arranged).to eq(arranged.uniq)
    expect(arranged).to all(satisfy { |path| Rails.application.routes.url_helpers.respond_to?(path) })
  end

  it "names every group in both languages" do
    %i[en ar].product(described_class::GROUPS.keys).each do |locale, key|
      expect(I18n.exists?("reports_hub.groups.#{key}", locale)).to be(true), "#{locale} #{key}"
    end
  end

  it "has a permission for every group, and nothing else opens a report" do
    keys = described_class::GROUPS.keys.map { |group| described_class.permission_key(group) }
    expect(Permission::KEYS.grep(/\Areports:/)).to match_array(keys)
  end

  it "finds the permission of a report from its path, its controller and its action" do
    expect(described_class.permission_for_path(:admin_accounting_labour_cost_reports_path)).to eq("reports:staff")
    expect(described_class.permission_for("admin/inventory/reports", "movements")).to eq("reports:inventory")
    expect(described_class.permission_for("admin/inventory/reports", "vendor_basket")).to eq("reports:purchases")
    expect(described_class.permission_for("admin/accounting/aging_reports", "receivable")).to eq("reports:sales")
    expect(described_class.permission_for("admin/accounting/aging_reports", "payable")).to eq("reports:purchases")
  end

  it "gives an unlisted action its controller's group, unless the controller spans two" do
    expect(described_class.permission_for("admin/accounting/budgets", "update")).to eq("reports:cash")
    expect(described_class.permission_for("admin/accounting/order_notes", "index")).to eq("reports:sales")
    expect(described_class.permission_for("admin/inventory/reports", "something_else")).to be_nil
  end

  it "knows which controllers are reports" do
    expect(described_class.report_controller?("admin/accounting/financial_statements")).to be(true)
    expect(described_class.report_controller?("admin/accounting/expenses")).to be(false)
  end
end
