# NexaPOS 2.1.3

**M-Pesa Till/Paybill payments checked over the shop's own Wi-Fi, even when the internet is down.**

- One device of the shop - normally the PC at the counter - can now receive the till phone's M-Pesa messages
  itself, over the shop's Wi-Fi or router. Turn it on in **Settings > M-Pesa Till Phone > Over the shop's Wi-Fi**
  (the administrator's password is asked), then tap **Set up the till phone** and scan the code with the till phone.
- The till phone keeps passing every message on to the shop server as before, and now also straight to the PC:
  - **Android:** NexaPOS 2.1.3 on the till phone does it by itself. Paste the link from the code under
    **M-Pesa messages from this phone > Over the shop's Wi-Fi, to the PC** and tap Turn on, then Test. A message
    the PC does not get at once is tried again for about 40 minutes, and the phone finds the PC again by itself if
    its address changes.
  - **iPhone:** two more Shortcuts automations, next to the ones for the shop server. The page the code opens has
    the steps.
- At checkout (Pochi/Buy Goods/Paybill), the code is checked with the shop server first, exactly as before. When
  the internet is down, or the server has not got the message yet, it is checked with the PC instead. The other
  tills of the shop ask the PC over the shop's network. Payments that only the PC has are marked "via Wi-Fi" in the
  list.
- A code used while the internet was down is told to the shop server later by the PC, so the same code cannot be
  used again once the internet is back. If the server says another sale had already used it, the PC shows it under
  Over the shop's Wi-Fi for the owner to look at.

**Good to know**

- The PC must be on, with NexaPOS open, and on the same Wi-Fi or router as the till phone. Only one device of the
  shop should receive; the setting says so if another one already does.
- Ask whoever looks after your router to reserve the PC's address, so it never changes. If it does change, the
  Android app finds the PC again by itself; an iPhone's two Wi-Fi shortcuts must be given the new address.
- The web app and the Lite till keep checking with the shop server only (a browser cannot receive messages over the
  network).
- Nothing changes on the shop's server: no server update is needed, and tills on 2.1.2 keep working with this
  version side by side.
- Backups move freely between 2.1.2 and 2.1.3.
