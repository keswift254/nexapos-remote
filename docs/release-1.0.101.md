# NexaPOS 1.0.101

**One sale, retail and wholesale prices together.**

- In the cart, every product that has a wholesale price shows its own Retail/Wholesale switch. Tap it to put just
  that line at the other price; the rest of the cart stays as it is.
- The Retail/Wholesale choice above the cart still puts every line at that price, and it is the price new lines are
  added at.
- When a sale has lines at both prices, the cart says so, the receipt (on screen, printed and PDF) and a reprint mark
  each wholesale line "(wholesale)", and the sale type reads "Retail and wholesale". Reports show it as
  "retail + wholesale". A sale at one price only looks exactly as before.
- A refund keeps the price each line was sold at.

**Expiry dates as DD-MM-YYYY** (Chemist features)

- Expiry dates are typed and shown as day-month-year, for example 30-06-2027 (the date picker fills it in the same
  way). Expiring Soon and the expired stock write-off note show them the same way.

**Good to know**

- The shop's sync server must be updated (nexapos-sync-1.0.101.zip) before this version is published: tills still on
  1.0.100 passing a 1.0.101 sale on over the shop's network would otherwise be held up.
- Tills still on an older version keep working; they show every line of a mixed sale at the price it was charged.
- A backup made with 1.0.101 can be restored only on NexaPOS 1.0.101 or later.
