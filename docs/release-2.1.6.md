# NexaPOS 2.1.6

**A new app icon, a shorter receipt, month-and-year expiry dates, and shorter security codes.**

**New app icon** (Android, Windows, Windows 7/8, web and iOS)

- The NexaPOS logo (the N with the till). The smallest Windows sizes (taskbar, title bar) show just the N, so it
  stays sharp. The Windows installer's shortcuts and the uninstall entry use it too.

**A shorter receipt** (screen, PDF and thermal printer)

- Subtotal and Discount are shown only when there is a discount.
- "Status: PAID" is gone; a status is shown only for a sale that is not paid yet.
- "Sale type" is shown only for wholesale (or a mix of retail and wholesale).
- The date and the cashier on one line ("9 Dec 2026 14:44 | Felix").
- How it was paid and the M-Pesa code on one line ("Paid: M-Pesa | UL9HN5RA26"); the "(Manual)" is gone.
- No dashed line between the items and the total.
- A shorter barcode (it still scans). The Support / Installation line stays.

**Chemist features**

- **Expiry is month and year** (MM-YYYY, like 12-2026), as printed on the pack. The medicine counts as good to the end
  of that month. The calendar button now picks a month and opens on this year (it used to open a year ahead, so
  tapping 25 gave next year's date). Dates saved by 2.1.5 show as their month and year.
- **Change only the expiry:** in Adjust stock, leave the quantity empty and type the expiry. All the stock now in
  stock gets that expiry; the quantity does not change.
- **Wholesale price on cheap items:** it is never below the cost or above the retail price any more (retail 2 gave a
  wholesale price of 0.00). Retail 2 gives cost 1.50 and wholesale 1.67.

**Security**

- The authenticator setup key is 16 characters, shown in groups of four (ABCD EFGH IJKL MNOP). Keys already set up
  keep working.
- The support recovery field is ready for the new 6-character support codes (letters and numbers, not case
  sensitive). The long codes still work until the licence server issues the short ones.

**Good to know**

- No database change: a 2.1.6 backup restores on 2.1.5 and the other way round.
- Nothing changes on the shop server.
