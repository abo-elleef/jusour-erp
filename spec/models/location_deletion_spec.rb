# frozen_string_literal: true

require "rails_helper"

RSpec.describe Location, "deletion", type: :model do
  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }
  let(:location) { create(:location, company: company) }

  before { Current.company = company }

  it "keeps a location that has an order, and the order keeps its branch" do
    order = create(:order, company: company, user: owner, location: location)

    expect(location.destroy).to be false
    expect(location.errors.full_messages).to eq([I18n.t("admin.locations.delete_blocked", name: location.name)])
    expect(order.reload.location_id).to eq(location.id)
  end

  it "keeps a location that still holds stock, but not one with only empty stock rows" do
    row = create(:ingredient_location, location: location, quantity_on_hand: 5)
    expect(location.destroy).to be false

    row.update_columns(quantity_on_hand: 0)
    expect(described_class.find(location.id).destroy).to be_truthy
  end

  it "deletes an unused location along with its staff and transfer template links" do
    UserLocation.create!(user: owner, location: location)
    template = StockTransferTemplate.new(company: company, name: "Daily", default_from_location: location)
    template.save!(validate: false)

    expect(location.destroy).to be_truthy
    expect(UserLocation.where(location_id: location.id)).to be_empty
    expect(template.reload.default_from_location_id).to be_nil
  end

  # A table that points at locations and is missing here makes delete fail with a
  # 500 (foreign key) or leaves rows pointing at a branch that is gone.
  it "says what happens to every table that points at a location" do
    connection = ActiveRecord::Base.connection
    handled = described_class.reflect_on_all_associations(:has_many)
      .select { |r| r.options[:dependent] }
      .map { |r| [r.klass.table_name, r.foreign_key.to_s] }

    columns = connection.tables.flat_map do |table|
      keys = connection.foreign_keys(table).select { |fk| fk.to_table == "locations" }.map(&:column)
      named = connection.columns(table).map(&:name).select { |c| c == "location_id" || c.end_with?("_location_id") }
      (keys | named).map { |column| [table, column] }
    end

    expect(columns - handled).to be_empty
  end

  it "lists only real restricting associations as history" do
    Location::HISTORY_ASSOCIATIONS.each do |name|
      expect(described_class.reflect_on_association(name)&.options&.dig(:dependent)).to eq(:restrict_with_error), name.to_s
    end
  end
end
