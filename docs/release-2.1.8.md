# NexaPOS 2.1.8

**Signed Windows updates, a 4-digit email code before paying, a clearer receipt, and an app lock that can stay open.**

**Security**

- **Windows installs only updates signed by NexaPOS.** Before downloading anything, a Windows till (including the
  Windows 7/8 edition) checks that the update details carry NexaPOS's signature. If the signature is missing or anything
  was changed, nothing is downloaded or installed and the till says so. Someone who got into the update server could
  no longer send a program to the tills.
- **Confirm your email before paying.** After choosing a plan, a 4-digit code is emailed to the address given; typing it
  goes on to the payment page. "Send a new code" and "Different email" are there. An email already confirmed on the
  same device in the last day goes straight to paying.

**Receipts** (screen, PDF and thermal printer)

- **Bigger, clearer writing:** the printer's normal font again (the small one was too cramped).
- **Name / Qty / Price / Amount** over the items, with the numbers in columns. A long name wraps onto the next line
  instead of being cut.
- The date on its own line, and **"Served by: ..."** under the payment.
- **Powered by NEXAPOS** straight under the WhatsApp line.
- The TOTAL always stays on one line (a long amount prints tall, a short one big).
- **Chemist features:** the receipt ends **"We wish you a quick recovery!"**. A tick box on the receipt screen switches it
  back to "Thank you for shopping with us!" for that receipt.

**Everyday use**

- **App lock: Never.** Security & Privacy > Lock NexaPOS after > Never: NexaPOS locks only when it is closed or someone
  signs out.
- **Cashiers see Expiring Soon** on their dashboard (Chemist features), with the count. Only owners and managers can
  write expired stock off.

**Good to know**

- No database change: a 2.1.8 backup restores on 2.1.7 and the other way round.
- Nothing changes on the shop server. The licence server gets the email-code step and stores the update signature.
- From now on every release must be signed (with the local signing page) before it is published.
