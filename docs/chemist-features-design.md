# Chemist features (1.0.100) - working design

Owner, 2026-12-04: build A + B + C together ("Build all at once"), behind one shop-wide switch,
Settings > Chemist features, off by default (other shops see no change). Branch `chemist-features`, cut from
1.0.99 (b83602f).

## Hard constraints found in the code (2026-12-05)

1. **No new sync tables.** The sync server accepts only 10 tables (`SYNCED_TABLE_NAMES` in the platform's
   public/index.php); a change for any other table makes it refuse the device's WHOLE upload ("Malformed change
   entry"), which would stall that till's sync. So every chemist field lives in an existing table, as new nullable
   columns locally and as new keys in the JSON payload on the server (the server stores payloads as they come).
2. **Older app versions must never wipe chemist fields.** An older till drops payload keys it does not know and,
   when it edits a product, pushes the row without them. The server does not record app versions, so no guard can
   rely on knowing who is old. The rules (built and tested 2026-12-05):
   - app, receiving: a key that is ABSENT from a pulled payload leaves the local column as it is;
   - server, push_changes: a new revision of a products / sales / business_settings row that lacks a chemist key
     takes the value from the revision stored before it (ChemistFields::carryForward), so the stored row and every
     later snapshot keep it;
   - app, sending: NULL in a chemist column means "not known" (rows made before the feature, rows pulled while the
     till ran an older version). A NULL field is LEFT OUT of every payload (cloud push and LAN export alike), so the
     server carries the shop's value forward instead of receiving an empty one. A value taken away is stored as a
     value (false, "[]") and is sent. Ordinary records therefore look exactly as before (the contract fixtures and the
     Lite till's exact-key records are unchanged). Product edits write the chemist columns only when the user changed
     them;
   - server, re-sends: whether a re-sent revision is "the same" ignores the chemist fields entirely and keeps the stored
     copy - a till that updated, an older till's re-send of a carried-forward revision, and a LAN relay rebuilt from a
     copy that knows them must never clash (a clash stalls the till's whole upload);
   - a till that ran an older version while others used the features missed them for good (it dropped them and nothing
     sends those rows again): once per till, after a pull, it asks `chemist_fields` (each table) and fills in only its
     NULL columns, with no new revision (applyingShopChanges + keepingUpdatedAt). An older server that cannot answer is
     asked again next sync. A shop that never turned the switch on answers nothing at once.
   - accepted limit: plain row-level last-write-wins when an older till's NEWER edit reaches the server before the
     chemist edit it raced with (the chemist edit then loses on other tills, as any older concurrent edit does).
3. **The iPad Lite till** writes sales through the strict SyncGuard (exact keys only) and reads products through
   LiteCatalog. It cannot ask for prescription details or sell packs.

## A. Expiry dates and batches

- `stock_movements` + `batchNumber` (text, nullable) + `expiryDate` (text `YYYY-MM-DD`, nullable), set only on
  stock coming IN (opening stock, Adjust stock > add) when the switch is on.
- Cashiers never pick a batch. Earliest expiry goes out first, so the stock still on the shelf is in the
  LATEST-expiring batches: walk the product's batches from the latest expiry back, filling each up to what it
  received, until the product's current stock is used up. No per-sale batch bookkeeping, old apps and Lite keep
  working, and totals stay exactly the product's stock.
- "Expiring soon" (dashboard + Reports): batches with stock left that expire within N days (default 90, settable)
  and those already expired; quantity and batch number. "Write off" = an ordinary negative stock adjustment of the
  expired quantity with a note (earliest-out means it comes off the expired batch first - consistent with the walk).

## B. Prescription-only medicines

- `products` + `prescriptionOnly` (bool, default false).
- Checkout: a cart with one of them asks for patient name, prescriber and prescription number before the sale
  completes; stored on `sales` + `patientName`, `prescriberName`, `prescriptionNumber` (nullable).
- Report: Prescription register (date, sale number, items, patient, prescriber, prescription number), printable.
- Lite: LiteCatalog leaves prescription-only products out; SyncGuard refuses a Lite sale line of one.

## C. Selling by box, strip or tablet

- Stock is counted in the smallest unit; the product's own prices are per unit.
- `products` + `packs` (JSON text, nullable): `[{"name":"Strip","units":10,"retailPriceCents":5000,
  "wholesalePriceCents":...}]`.
- A cart line of a pack: `sale_items` + `packName`, `packUnits` (nullable; null = single units). `quantity` counts
  packs, the price is the pack's; the stock movement is quantity x packUnits. Receipt "2 x Strip (10)".
- Refunds give back quantity x packUnits. Reports count units (quantity x packUnits).
- Lite sells single units only; a Lite refund of a pack line is refused ("refund it on the main till").

## Release order

Platform (carry-forward + Lite rules) and the Lite site BEFORE the app, like the trial.

## What the app shows (built 2026-12-05)

Nothing below appears while the switch is off; a shop that never turns it on sees 1.0.99.

- **Settings > Chemist features** (administrators): the switch and the warning days (7-365, default 90). The switch
  follows the business settings row live, so turning it on at one till shows at the others as soon as sync brings it.
- **Expiring Soon** (dashboard button and Reports, administrators and managers): expired batches and those expiring
  within the warning days, with the quantity still on the shelf; expired stock is written off with one button (an
  ordinary stock adjustment with a note naming the batch).
- **Product form**: "Prescription-only medicine", up to 6 packs (name up to 30 characters, 2-10000 single units, its own
  retail and wholesale price), and a batch number and expiry for the opening stock. **Adjust stock**: batch and expiry
  for stock added.
- **Selling**: picking a medicine with packs asks "Sell X by" (single unit or each pack, with how many are in stock);
  each pack is its own cart line at its own price. A cart with a prescription-only medicine asks for the patient, the
  prescriber and the prescription number before the sale (every payment way: cash, M-Pesa prompt, Till/Paybill, split);
  the service checks it again from the settings row, so a stale screen cannot skip it.
- **Receipts** (screen, PDF, thermal) name the pack ("Panadol Strip (10)") and print the patient and the prescription.
- **Reports > Prescription register** (administrators and managers): the sales made on a prescription in a period,
  oldest first, with refunds marked; printable (A4 landscape PDF).
- **Refunds** give back packs (their single units go back on the shelf). The Lite till refuses to refund a pack line
  ("refund it on the main till").

## Release notes to carry

- A backup (shop archive) made by 1.0.100 cannot be restored on an older app: the older app refuses the new columns.
  Restore it on 1.0.100 or later.
