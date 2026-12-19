# NexaPOS 2.1.11

**Big *and* sharp printed receipt writing.**

**Receipt**

- **Sharp, big letters.** 2.1.10 printed the printer's own letters at double height, and they came out blurry and
  stretched. The receipt is now drawn in a clean font (Roboto Mono) and sent to the printer as pictures - the way the
  barcode has always been printed - so the letters are about one and a half times the printer's normal size, at their
  natural shape, with crisp edges. Only the shop name, the column labels, the payment details and TOTAL are bold.
- **No ".00" on whole amounts.** Prices, amounts and totals show "KES 13,390" instead of "KES 13,390.00" (an amount
  with cents, such as 12.50, keeps them) - on the printed receipt, on screen and in the PDF.
- A line now holds 22 characters on 58 mm paper and 33 on 80 mm (was 32 / 48), so longer names wrap more often. Shop
  name and TOTAL stay extra large; a long shop name or e-mail line is drawn a little smaller rather than cut in two.
- **Short receipt number.** The receipt shows at most 5 letters / numbers: the last five of the sale's full number
  ("E71CE7-20261211093149-TJ4W" shows as "9TJ4W" - the same characters that end it in Reports). The barcode is
  unchanged. Printed receipt, screen and PDF.
- On 58 mm paper, when the prices and amounts are too wide to sit side by side, each item shows its name, then
  "quantity x price" and the amount.
- If a receipt can't be drawn as pictures for any reason, it still prints - in the printer's own letters at normal
  size.

**Good to know**

- Everything from 2.1.10 and 2.1.9 is included.
- No database change; nothing changes on the shop server or the licence server.
- Signed with the MAIN update key like 2.1.8 - 2.1.10.
