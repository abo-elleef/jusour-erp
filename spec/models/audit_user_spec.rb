# frozen_string_literal: true

require "rails_helper"

RSpec.describe AuditUser do
  let(:company) { Current.company }
  let(:user) { create(:user, :owner, company: company) }
  let(:ingredient) { create(:ingredient, company: company) }

  after { Audited.store.delete(:current_user) }

  # The lambda is what Audited stores during a web request.
  { "a web request" => ->(user) { -> { user } }, "a background job" => ->(user) { user } }.each do |source, stored|
    it "records the real user on unit and supplier changes from #{source}" do
      ingredient && user
      Audited.store[:current_user] = stored.call(user)
      described = [
        IngredientUnit.new(ingredient: ingredient).send(:write_unit_audit, "unit_added", "unit" => "box"),
        SupplierIngredient.new(ingredient: ingredient, supplier: Supplier.new(name: "Acme"))
                          .send(:write_supplier_audit, "supplier_linked")
      ]

      expect(described.map { |audit| audit.reload.user }).to eq([user, user])
      expect(described.map(&:username)).to eq([nil, nil])
    end
  end

  it "is nil when nobody is signed in" do
    Audited.store.delete(:current_user)
    expect(described_class.current).to be_nil
  end
end
