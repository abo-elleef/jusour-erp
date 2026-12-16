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
end
