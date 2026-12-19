# NexaPOS 2.1.5

**Receipts use the paper better and carry the shop's P.O. Box, email and payment details. Chemists get an expiry alert,
prices that fill themselves in, and a one-tap 10% discount.**

**Receipts** (screen, PDF and thermal printer)

- They use the paper's width: smaller margins, and slightly smaller writing. The thermal printer uses its smaller font
  (42 characters a line on 58 mm paper instead of 32).
- "Powered by NEXAPOS" has moved from under the shop's name to the very bottom, after the barcode.
- Under the shop's name: the address, the **P.O. Box**, the phone as **"Tel: ..."**, and the **company email**.
- Above "Thank you": where a customer can pay the shop - **Paybill and account number**, **Buy Goods till**, or
  **Pochi la Biashara**.
- All set in **Settings > Business, Receipts & Themes** (each one optional).

**Chemist features** (only while Settings > Chemist features is on)

- **Expiry alert on the dashboard:** how many medicines have expired stock, or stock that expires within the warning
  days. Tapping it opens Expiring Soon. The Expiring Soon button shows the same count. Administrators and managers see
  it (cashiers cannot open Expiring Soon).
- **Prices fill themselves in on the product form:** typing the retail price fills in the cost price (retail x 0.75, to
  the cent) and the wholesale price (cost x 1.111, rounded to the nearest 5). Retail 100 gives cost 75.00 and wholesale
  85.00. A cost typed by hand fills in the wholesale from it. Either can still be changed by hand.
  - **Settings > Chemist features** has the switch for this and both factors (0.75 and 1.111 to start with), with an
    example of what they give.
- **10% off in the cart:** next to the Discount box, one tap gives 10% of the cart's total. It follows the cart as
  items are added or taken away. Typing an amount in the Discount box goes back to an ordinary discount. Tap again to
  remove it.

**Every shop**

- **Add product keeps a draft:** what was typed is kept when the form is left (going back, or the app closing). It is
  there again the next time Add product is opened, with a **Start over** button. It is cleared once the product is
  created. This applies to adding a product, not editing one.

**Good to know**

- **Shop server first.** The shop server learns the new business settings fields (nexapos-sync-2.1.5.zip) before 2.1.5
  is published. Then a till still on 2.1.4 that saves the business details keeps the new values, and a till that
  updates fetches them once.
- Tills on 2.1.4 and 2.1.5 work side by side. A 2.1.4 till does not show the new receipt lines or the expiry alert.
- **A backup made on 2.1.5 restores only on 2.1.5 or newer** (the database gained columns). A 2.1.4 backup restores on
  2.1.5.
- The NexaPOS Lite till (old iPad) is unchanged: its receipt does not show the new details yet.
- After updating, print one test receipt on each thermal printer to check that the smaller font prints well.
