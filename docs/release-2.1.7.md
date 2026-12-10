# NexaPOS 2.1.7

**Expiring medicines show on the Expiring Soon button, a quicker expiry field, and the WhatsApp line on receipts.**

**Chemist features**

- **No more banner on the dashboard.** The Expiring Soon button shows how many medicines have expired or expire soon,
  and turns **red** while there are any. Hovering over it (or a long press) says what the number means.
- **Typing an expiry:** the dash comes by itself once the month is typed - `12` becomes `12-`, `3` becomes `03-` - so
  only the year is left to type. A dash typed anyway is not doubled; backspace works as usual.
- Checked with 50 medicines on Expiring Soon on a phone: all listed, long names fit, and writing one off keeps the
  place in the list.

**Receipts** (screen, PDF and thermal printer)

- The NexaPOS line now reads **"For installation send WhatsApp: 0768415017"** (it was "Support / Installation").

**Good to know**

- No database change: a 2.1.7 backup restores on 2.1.6 and the other way round.
- Nothing changes on the shop server.
