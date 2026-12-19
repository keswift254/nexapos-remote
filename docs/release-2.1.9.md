# NexaPOS 2.1.9

**Windows updates always finish, even if NexaPOS is opened while one is running.**

**Windows**

- **Updates can no longer stop half way.** If someone opened NexaPOS while an update was installing, the update could
  stop half way: the till kept the old screens while it already said it was on the new version, so it never offered
  the update again. Now NexaPOS waits while an update runs (opening it during an update does nothing; it opens by itself
  when the update is done), and the update gets past any copy of NexaPOS still in use.
- A till left half updated by 2.1.8 is offered 2.1.9 as usual, and 2.1.9 replaces every file.

**Good to know**

- Everything from 2.1.8 is included (signed updates, email code before paying, the new receipt, app lock Never,
  Expiring Soon for cashiers).
- No database change; nothing changes on the shop server or the licence server.
- Signed with the MAIN update key like 2.1.8.
