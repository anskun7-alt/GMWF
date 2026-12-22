# GMWF 1.6.8.2: fixes

22 December 2026. A fix for 1.6.8. **Do not use the 1.6.8 files built on 21 December:** wide windows (Fix family, Edit Prescription, batches and others) did not open in them.

**Update all PCs of a branch on the same day, the server PC first.**

- **Wide windows open again:** Fix family, Edit Prescription, medicine batches, Edit facilities, the employee form, School enrollment and others.
- **Patients finds everyone in a branch** on an HQ PC. The first time, it downloads the whole branch. A CNIC that is not on the PC is looked up online.
- **The server never says "received" for something it could not save** (requests, decisions, patient deletes, token approvals). The desk keeps it and sends it again.
- **The server starts taking desks sooner**, keeps trying to start by itself, and hears stock changes again after an internet error.
- **A PC whose clock was set back** no longer loses its later edits.
- **Hybrid desk:** the open patient does not change while medicine is being given.
- **Doctor:** Save cannot run twice, and a prescription cannot be changed after its medicine was given.
- **Reception:** a token that failed to issue can be issued again at once.
- **Med Inventory > History** no longer crashes on some decisions.
- **User settings:** Save no longer hangs without internet, and says honestly when a password was not changed.
