# Support playbook (CC-024)

What to do when a customer reports a problem. Contact is email only: r93.hamad@gmail.com. Never ask a customer for
card numbers, PINs or passwords.

## First step, every time
1. Ask them to tap **Settings › Send app health to support**. The report is redacted (`Redact` + `HealthReport` in
   Core): no invoice contents, names, card data or PINs. It shows app version, saves that failed, sync waiting/failed,
   payments left unknown, print jobs waiting, and recent errors.
2. Ask for the TestFlight/App Store version (Settings › About) and, for a crash, the crash report from TestFlight
   (TestFlight app › ChargeCheck › Send Feedback, or Settings › Privacy › Analytics Data).

## By problem

| They say | Look at in the health report | What to do |
|---|---|---|
| "The app crashes" | recent errors; version | Get the crash report. Check it against the latest fixes (e.g. 9 Dec: deleting invoices/prices). Fix, test, beta. |
| "My invoices/prices disappeared" | saves failed (SaveHealth) | Settings › Recently deleted (30 days) first. Then their last backup (Settings › Backup › Restore: it checks the file before replacing anything and rolls back on failure). Never tell them to delete the app. |
| "The other phone doesn't show my sales/tables" | sync waiting/failed; iCloud signed in | Both phones signed in to the same iCloud, iCloud Drive on, the till open (tills catch up every ~30 s; Tables: pull down). Failed writes retry from 30 s up to every hour, also after a restart. A damaged/half-downloaded file from another till is refused and a banner shows: re-open the till on that phone. |
| "A card payment shows Unknown" | payments unknown | Never take the money again. Check the card machine / card company app for that time and amount. If taken: confirm it in the sale. If not: take payment again. Unknown payments are checked again on every launch. |
| "Gift card / account used twice" | — | Customers › "Went over" lists overspends found when tills synced. Decide with the customer; the history shows which till and when. |
| "Receipt didn't print" | print jobs waiting | Till menu › Print waiting receipts. Jobs are kept until printed; printing a sale again prints COPY. Check printer power/Wi-Fi/Bluetooth. |
| "Overcharge looks wrong" | — | Open the invoice: unsure matches are amber and not counted until confirmed; the line shows the printed text. Ask for the invoice photo if needed. |
| "I was charged but don't have Pro" | — | Settings › Your plan › Restore purchases. Settings shows the plan Apple says is active. Refunds go through Apple (reportaproblem.apple.com). |

## If many customers report the same thing (an incident)
1. Note when it started and which version. If a beta caused it, send a beta with the fix the same day (one beta a day).
2. For the App Store version: fix, test, and ask Ramyar before submitting (never submit without his yes).
3. Reply to each customer when it's fixed, saying which version has the fix.
