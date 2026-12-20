# NexaPOS 2.1.17

**M-Pesa says why a payment did not go through.**

- When an M-Pesa prompt ends without payment, the waiting screen now shows M-Pesa's own reason (for example "Request
  cancelled by user" or "DS timeout user cannot be reached") instead of always guessing that the customer cancelled it.
  With no reason given, the old wording stays.
- Payment Settings > M-Pesa Daraja: more room between the boxes, so the hint under "Store number" no longer looks like
  the title of the "Till number" box.

**Good to know**

- Everything from 2.1.16 is included. No database change.
- Works with the shop server as it is now (live since 2026-12-21: prompts Safaricom never delivers end after 3 minutes
  with a clear reason, which this version shows).
- Signed with the MAIN update key like 2.1.8 - 2.1.16.
