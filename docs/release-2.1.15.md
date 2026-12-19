# NexaPOS 2.1.15

**Windows is fast again.**

Since the glass look (2.1.12), NexaPOS on Windows could take a long time to draw each screen - scrolling, typing and
opening screens lagged. Measured on a shop PC (Intel HD Graphics, 1920x1080) scrolling a long list:

| | Before the glass look | 2.1.12 - 2.1.14 | 2.1.15 |
|---|---|---|---|
| Time to draw each frame | 27 ms | 176 ms | 2.1 ms |

- The soft glass background is now drawn once and reused, instead of being drawn again for every frame. It looks the
  same. This makes every version faster (Windows, Android and the web), not only Windows.
- NexaPOS for Windows 10/11 now draws with the same engine as the Windows 7/8 edition, which is much faster on most
  shop PCs' graphics.

**Good to know**

- Everything from 2.1.14 is included.
- No database change; nothing changes on the shop server.
- Signed with the MAIN update key like 2.1.8 - 2.1.14.
