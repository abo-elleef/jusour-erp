# frozen_string_literal: true

# Reports open by Reports page section: one permission per section
# (reports:daily … reports:staff, see ReportsHub). accounting:reports and
# leads:reports go away. Every role gets the sections it could open before:
#
#   daily, statements, menu  ← accounting:reports
#   cash                     ← accounting:reports or accounting:ledgers (treasury movements)
#   sales                    ← accounting:reports; or, for a role that is not a
#                              rep limited to their own clients, leads:reports or
#                              customers:manage where the company sells on credit
#   inventory                ← inventory:view
#   purchases                ← accounting:reports (supplier aging) or
#                              inventory:view with inventory:view_costs
#   staff                    ← payroll:view
#
# A section joins reports that used to need different keys, so a role that
# opened only part of one now opens all of it. Owners untick what they want.
#
# Raw SQL on purpose (no app models in migrations).
class SplitReportPermissions < ActiveRecord::Migration[7.1]
  # Mirrors Company#feature_enabled?(:ar_credit_sales): an override wins, else
  # it is off for restaurants only.
  CREDIT_SALES = <<~SQL.squish
    company_id IN (
      SELECT id FROM companies
      WHERE CASE WHEN feature_overrides ? 'ar_credit_sales'
                 THEN feature_overrides -> 'ar_credit_sales' = 'true'::jsonb
                 ELSE business_type IS DISTINCT FROM 'restaurant' END
    )
  SQL

  # A sales rep limited to their own clients (Sales::OwnershipScope#limited?)
  # never reached the sales-area reports, whatever their keys: giving them the
  # section would open the customer aging report, which lists every client.
  NOT_A_REP = "(key = 'owner' OR permissions @> '[\"sales:see_all\"]'::jsonb)"

  def self.has(key)
    "permissions @> '[\"#{key}\"]'::jsonb"
  end

  GRANTS = {
    "reports:daily" => has("accounting:reports"),
    "reports:statements" => has("accounting:reports"),
    "reports:menu" => has("accounting:reports"),
    "reports:cash" => "#{has('accounting:reports')} OR #{has('accounting:ledgers')}",
    "reports:sales" => "#{has('accounting:reports')} OR " \
                       "((#{has('leads:reports')} OR (#{has('customers:manage')} AND #{CREDIT_SALES})) AND #{NOT_A_REP})",
    "reports:inventory" => has("inventory:view"),
    "reports:purchases" => "#{has('accounting:reports')} OR (#{has('inventory:view')} AND #{has('inventory:view_costs')})",
    "reports:staff" => has("payroll:view")
  }.freeze

  def up
    GRANTS.each { |key, condition| grant(key, condition) }
    execute "UPDATE roles SET permissions = permissions - 'accounting:reports' - 'leads:reports', updated_at = NOW()"
  end

  # Close, not exact: a role that held any of the accounting sections gets
  # accounting:reports back, and leads:reports follows the sales section.
  def down
    grant("accounting:reports", %w[daily statements menu].map { |s| self.class.has("reports:#{s}") }.join(" OR "))
    grant("leads:reports", self.class.has("reports:sales"))
    keys = GRANTS.keys.map { |key| "'#{key}'" }.join(" - ")
    execute "UPDATE roles SET permissions = permissions - #{keys}"
  end

  private

  def grant(key, condition)
    execute <<~SQL.squish
      UPDATE roles SET permissions = permissions || '["#{key}"]'::jsonb, updated_at = NOW()
      WHERE (#{condition}) AND NOT permissions @> '["#{key}"]'::jsonb
    SQL
  end
end
