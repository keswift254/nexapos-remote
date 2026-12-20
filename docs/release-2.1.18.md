# NexaPOS 2.1.18

**M-Pesa transaction codes on Daraja sale receipts.**

- A new sale paid through the shop's own M-Pesa Daraja keys shows Safaricom's transaction code beside "Paid: M-Pesa" once the shop server has it. The NexaPOS receipt number remains separate.
- Reopening an already-paid Daraja receipt checks for a code saved by the shop server and adds it to the receipt in the background. The receipt still opens when offline.
- Ordinary Paystack sale references are never shown as M-Pesa transaction codes.
- Paystack payout setup and status appear directly under the Paystack payment option in Settings.
- Saving enabled Chemist features adds any missing common medicine categories to the shop's Categories list, including for shops that already had Chemist features on.

**Good to know**

- The payment was already confirmed by the shop server before the receipt opens. This update changes receipt details, not payment approval or stock movements.
- No database or shop-server update is needed.
