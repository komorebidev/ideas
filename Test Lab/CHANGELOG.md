# Test Lab changes

Newest first. Each entry: what changed and why, in a few lines.

## 2026-12-09 · VM shuts down at 18:30
- Auto-shutdown moved from 19:00 to 18:30 so it no longer clashes with the 19:00 cleanup.
- Applies to labs built from now on.

## 2026-12-09 · Building animation and timer
- **Building** card now has a little hard-hat monitor stacking blocks, and an elapsed timer.
- The page checks every 15 s and reloads only when the build is done, so the animation never freezes.
- After 15 minutes it suggests checking the run on GitHub.

## 2026-12-09 · Web app moved to `vmpanel-<suffix>`
- Lab Cleanup deletes every resource group with **"lab"** in its name, so `testlabapp-<suffix>` was wiped nightly.
- The permanent half now lives in `vmpanel-<suffix>` (no "lab", no "test").
- Lab Cleanup docs now show the real patterns.

## 2026-12-09 · Build lab button, Key Vault, email sign-in
- **Build lab** on the page brings the VM back after the 19:00 delete (5–10 min), with Remote Desktop allowed from your IP.
- **Allow my IP** when you move between home and office.
- **No secrets to type:** one random VM password in Key Vault, reused by every rebuild. Replaces the old `${today}Pass!` pattern.
- **Email-code sign-in**, invite only, through Tango's External ID tenant.
- **GitHub Actions** deploys the app on push and builds the lab on request.
- Bicep split into a permanent half (`main.bicep`) and the nightly lab (`lab.bicep`).

## 2026-11-27 · Deploy scripts
- `zip.py` and `deploy.ps1` copied from Tango, so both apps deploy the same way.

## 2026-11-27 · New design
- Replaced the plain Bootstrap page: big IP with copy, hidden password with reveal, coloured status, phone layout.

## Before
- One Bootstrap page with the VM status, IP, credentials and Start/Stop. Password typed in on every deploy.
