# NexaPOS 1.0.98

**The dashboard no longer warns that data is waiting to be uploaded.** A device that has been offline for a while
uploads everything by itself once it is back online, so the person at the till does not need to be told. The red
"Your data is not reaching the cloud" card and the "records still to be uploaded" card are gone from the dashboard.

The same note is now on **Settings > Sync & Invites**, under Sync status, for whoever checks sync on purpose. It is a
calm note, not a red alarm. Tapping it still shows the details, and tapping the Sync now button refreshes it straight away.

Nothing changes in how syncing works. Waiting data is kept on the device and in its backups, and it uploads as soon as
the device can reach the shop server.
