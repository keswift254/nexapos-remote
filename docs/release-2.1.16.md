# NexaPOS 2.1.16

**Shop sections, and M-Pesa prompts on your own Safaricom Daraja keys.**

- **Shop sections (Settings > Shop sections, off until you turn it on).** Put each category in Pharmacy, Cosmetics or
  General store. Reports can then be viewed for the whole shop or for one section; Pharmacy can also be viewed by its
  own categories. Expenses can be tagged with a section, and a section's report takes away only its own expenses
  ("Whole shop" expenses show in the whole-shop report).
- **Payment Settings** (was "Payments & Payouts"). At the top you choose how customers pay by M-Pesa prompt and card:
  - **Paystack**, as before, and/or
  - **M-Pesa Daraja with your own keys**: your till (store and till numbers) or paybill (and account), with the
    Consumer Key, Consumer Secret and Passkey from Safaricom's Daraja portal. The shop's server checks them with
    Safaricom before keeping them, keeps them locked, and never sends them back to any device.
  - With both on, you pick which one sends the M-Pesa prompts. The cart still shows one M-Pesa button.
  - Only the shop's main device, in the installed app, with the administrator's approval, can change these.
- The NexaPOS logo on the sign-in screen; "Expires soon" is now amber; Expiring Soon has a search box.

**Good to know**

- Everything from 2.1.15 is included.
- Small database change (a section on categories and expenses); existing data is kept as it is.
- Needs the shop server update from 2026-12-20, which is already live. Older apps and the Lite till keep working; their
  M-Pesa prompts follow the shop's choice too.
- Signed with the MAIN update key like 2.1.8 - 2.1.15.
