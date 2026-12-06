# NexaPOS 2.1.4

**Payments that reach the PC over the shop's Wi-Fi are checked with the shop server, so a made-up message is caught.**

The till phone passes every M-Pesa message on twice: to the shop server, and over the shop's Wi-Fi to the PC. Each one
has its own key. Since 2.1.4 the PC compares the two, so a message sent to the PC by someone who got hold of its Wi-Fi
key is found:

- **The shop server is the witness.** As soon as the PC can reach the shop server, it looks for each Wi-Fi payment there.
  - Same code and amount on the server: the payment is confirmed.
  - Another amount: flagged, "the shop server has it for another amount".
  - Never there once the till phone has had time to send it (30 minutes, or longer after the internet was down, up to
    6 hours): flagged, "the shop server never got it".
- **Other flags:**
  - A message that came to the PC another way than the till phone's usual one (another program or address): "not sent
    the till phone's usual way".
  - A second message with the same code for another amount: "a second message gave another amount".
- **At checkout**, a till that can reach the shop server no longer takes a payment that only the PC has. It asks the
  server again for a few seconds, and if the server still has not got it, nothing is sold and the cashier is told to
  look for the message on the till phone. While the internet is down, the PC decides on its own, as in 2.1.3.
- **Where the flags show:**
  - On the PC: **Settings > M-Pesa Till Phone > Over the shop's Wi-Fi > Payments to check**, with why, which sale used
    it, and a **Checked** button for the owner.
  - In the cart's Till/Paybill list: **Check it** and the reason, next to the payment. A flagged payment is never used
    by itself.
  - On the PC's dashboard: a banner while there are payments to check.
- **Setting up the till phone:** each box now says where a pasted key belongs. The shop server box takes the key that
  starts with npk_; the Wi-Fi box takes the whole Link from the PC (not the Key, which is for iPhone Shortcuts only).

**Good to know**

- Keep the till phone passing messages on to the shop server as well: it is what the PC checks against. A shop whose
  till phone sends to the PC only is not checked, and nothing is flagged for it.
- While the internet is down, a made-up message can still be used at checkout. It is flagged as soon as the internet is
  back. Someone who has both keys (the shop server's and the Wi-Fi's) can only be caught by checking the till's own
  M-Pesa statement.
- Nothing changes on the shop's server: no server update is needed. Tills on 2.1.3 and 2.1.4 work side by side (a 2.1.3
  till keeps taking Wi-Fi payments as before).
- Backups move freely between 2.1.3 and 2.1.4.
