# Pay an expense or income category directly from a voucher

Status: decisions confirmed 2026-12-19. Phases 1 to 3 built 2026-12-19 on `feature/direct-category-vouchers`; phase 4 not started.

## Goal

When money moves now, one voucher is the whole record: pick a category, and it posts straight to that category. Expense and Income stay for what has no cash movement yet (unpaid bills, amounts due) and for records the system writes.

| | Debit | Credit |
|---|---|---|
| Payment voucher, Rent 300 | Rent 300 | Safe 300 |
| Receipt voucher, Catering 200 | Safe 200 | Catering 200 |

## What the real data says

Production backup of 18 Dec 2026, SAQR Fried Chicken, hand-entered records only:

| | Records | Paid in full by one voucher | Paid in parts or late | No voucher |
|---|---|---|---|---|
| Expenses | 1,545 | 1,540 | 0 | 5 |
| Incomes | 310 | 308 | 0 | 2 |

- 987 of those 1,848 vouchers were created later for old records; the other 861 were written with the record. All carry the record's own date.
- Every one named a treasury. None had a party, a recurrence or a reference number.
- **Branches are now in daily use:** none before December, 107 of 122 expenses in December. So the branch field must be there from the first day, not added later.
- Half of the recent expenses are entered in quick runs (505 of 930 since September within two minutes of the one before, same day and treasury). The form needs "save and add another" that keeps the date and treasury.
- Corrections since August, by field changed. Expenses: branch 59, treasury 24, description 14, amount 13, category 12, date 5. Incomes: amount 34, category 5, date 1, branch 1.
- Vouchers voided by hand: 79 by the person who wrote them, 12 by someone else.
- 4 vouchers (260 in all) were issued "on account" for cigarettes, a coffee and the like. That money never reached profit. This is what asking "what is it for?" prevents.

## Decisions (confirmed)

1. **One category per voucher.** So the category is a column on the voucher, with no separate table.
2. **Category, branch and notes can be corrected** on a voucher for a category, with a history; its entry is written again. Amount, date and treasury: void and reissue.
3. **Voiding keeps today's rule for every voucher:** the "void documents" permission (`accounting:void_documents`) on top of accounting access. The earlier idea (whoever wrote it, or an owner) was dropped the same day. Correcting category, branch and notes needs what editing an expense needs today.
4. **New expenses and incomes lose the treasury field** in the last phase.

## Rules

- A voucher is for **one** of: a category, an unpaid record or invoice, or a party's account. The form asks which, and nothing is preselected.
- Payments offer expense categories, receipts offer income categories. Never a system category ("Vendor purchases", cost of sales).
- **No system party on a category voucher**; type the name. Payroll counts every voucher to an employee as money paid to them.
- **Branch:** a field on the voucher, shown once a category is picked. Optional ("whole company"), unless the category is set to require one; then the voucher cannot be saved without it. It goes onto the journal entry, so every branch report picks it up. A voucher that pays a document has no branch: the document already carries it.
- What it was for (notes) is required, as the description is on an expense today.
- Voiding returns the cash, removes the entry, and takes the cost out of every report. The voided voucher still shows its category and branch.
- Old records are not converted.

## Phases

### 1. Posting (built, nothing visible)
- `vouchers.expense_category_id`, `income_category_id`, `location_id`; rules in `VoucherCategory`.
- `RecordVoucherService` takes `category:` and `location_id:`; the entry goes straight to the category.
- Category and branch cannot be deleted while a voucher uses them; merging branches moves the vouchers.
- `verify_money_paths` covers payment, receipt and both voids.

### 2. Reports (built)
**Add these vouchers to the existing records; do not switch the reports to the journal.** 151 expenses (about 324,917) and 26 incomes (about 919,883) have no entry in the journal, all dated up to 15 July 2026, and four expenses (2,165) sit on an old account number. Reading the journal would change past figures.

`ExpenseMovement` and `IncomeMovement` are read-only models over the records plus the active vouchers for a category. Used by:

| Place | Today | Change |
|---|---|---|
| Category analysis (and CSV) | Expense / Income | shared query |
| Budgets, actual column | Expense | shared query |
| Expenses and Incomes pages: list, totals, category totals, CSV | Expense / Income | show vouchers in the same list, linked to the voucher |
| Profit vs cash | treats ledger expense without an Expense row as non-cash | count these vouchers as paid |
| P&L drill-down links | open the Expenses / Incomes page | correct once that page lists vouchers |
| P&L, by branch, trial balance, general ledger, cash flow | journal / treasury | no change; phase 1 specs compare P&L, branch P&L and cash with an expense |

### 3. Voucher form and pages (built; the form has not been tried in a browser yet)
- Form: "What is it for?" with the three choices; searchable category select; branch field; receipt photo; "save and add another". Labels only, no hint paragraphs.
- Voucher page, print, list, CSV and search show the category and branch. Branch filter on the list.
- Correction of category, branch and notes.
- English and Arabic wording. Still to do: browser check while the user watches.
- A voucher can no longer be saved with nothing picked. Money goes on account only by choosing "A party's account" and naming a party in the system.

### 4. Make it the normal way (separate release)
- New expense / income: no treasury field, titled as an unpaid bill / amount due. A "paid now" link opens the voucher form.
- Existing records keep their treasury and keep working. Drawer payments, freight, shipment costs, drawer over/short and daily cost of sales are unchanged.

## Proof before merge

- **Same numbers:** category analysis, budgets, both pages and profit vs cash, old code against new, on the production copy for every month. With no category vouchers they must match to the cent.
- **Equivalence:** the same payment as an expense and as a voucher gives the same figures everywhere.
- **Void:** every figure returns to what it was.

## Found in the data, outside this plan

- **9 October sales are counted twice.** An income of 170,385 ("Friday 10/9" closing) is dated 10 September 2026; its voucher was voided by the owner six minutes later, and the same day was entered again for 170,305 dated 9 October. The first record still counts as September income and as money owed to us. It should be deleted.
- Six smaller records are in the same state (voucher voided, record left): expenses of 10, 15, 20, 40 and 55, and an income of 40. Each needs a person to say whether it is a duplicate.
- **Category analysis and the Incomes page miss till sales since 8 November** (4,168,613): the day close posts sales straight to the "تقفيل اليومية" account without an Income record, so the P&L figure is larger than the list it opens. One supplier invoice (1,500 of delivery) has the same gap on the expense side. Left as it is; needs a decision whether those belong in category analysis.

## Not included

Converting old expenses, several categories on one voucher, recurring vouchers, and removing the Expense or Income objects.
