# NexaPOS 1.0.100

**Chemist features, for pharmacies and chemists.** A shop turns them on in Settings > Chemist features (an
administrator). They are off for every shop until then, and a shop that leaves them off sees no change.

**Expiry dates and batches**

- Stock coming in (a new product's opening stock, or Adjust stock > add) can carry a batch number and an expiry date.
- Expiring Soon (on the dashboard and in Reports) lists the batches that have expired or expire within the warning
  days (90 unless the shop chooses 7 to 365), with how many are still on the shelf. Expired stock is written off with
  one button.
- Cashiers never pick a batch: the earliest expiry is taken to go out first.

**Prescription-only medicines**

- A product can be marked "Prescription-only medicine". A sale with one asks for the patient's name, the prescriber
  and the prescription number before it is completed (cash, M-Pesa prompt and Till/Paybill alike), and the receipt
  prints them.
- Reports > Prescription register lists the sales made on a prescription in a period, and prints it.

**Selling by box, strip or tablet**

- A medicine can have packs (for example Strip of 10, Box of 100), each with its own price. Picking it at the till asks
  how it is sold; stock is still counted in single tablets, so a strip takes 10 off the shelf.
- Receipts and reports name the pack ("Panadol Strip (10)"). A refund gives the pack's tablets back.
- The iPad Lite till sells single units only, does not offer prescription-only medicines while the features are on,
  and sends a refund of a pack back to the main till.

**Good to know**

- Tills still on an older version keep working and never wipe these details; they see them once updated.
- A backup made with 1.0.100 can be restored only on NexaPOS 1.0.100 or later.
