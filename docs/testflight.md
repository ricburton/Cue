# TestFlight releases

`./scripts/release.sh` archives the Release build (`Explore.Cue`, display name
"Cue") and uploads it to App Store Connect. Once Apple finishes processing
(~5–15 min), TestFlight installs it on testers' phones. With automatic updates
on in the TestFlight app, the phones pick up each new build by themselves.

## One-time setup

1. **Authentication** (pick one):
   - **API key (recommended, works headless over SSH/CI/remote Claude sessions).**
     App Store Connect → Users and Access → Integrations → App Store Connect API
     → Team Keys → generate a key with the *App Manager* role. Download
     `AuthKey_<KEYID>.p8` (Apple lets you download it only once) to
     `~/.appstoreconnect/private_keys/`, then create `Local.release.env`
     (gitignored) in the repo root:
     ```bash
     ASC_KEY_ID=<KEYID>
     ASC_ISSUER_ID=<issuer UUID shown above the keys table>
     ```
   - **Apple ID.** Sign in under Xcode → Settings → Accounts. Without this or a
     key, the archive fails with `No Accounts`.
2. **App record.** `Explore.Cue` already has an App Store profile, so the app
   record should exist. If the upload reports that no app matches, create it
   under Apps → + → New App with that bundle ID.
3. **Testers.** TestFlight tab → Internal Testing → create a group, e.g. "Phones",
   turn on automatic distribution, and add people who are App Store Connect users.
   They get every processed build with no review. For people outside the team,
   use External Testing: the first build of each version goes through a short
   beta review, and you can share a public link.
4. **Phones.** Install TestFlight from the App Store, accept the invite, and turn
   on Automatic Updates for Cue.
5. **Export compliance.** Each build asks about encryption before it can be
   tested. Answer once in App Store Connect, or add
   `INFOPLIST_KEY_ITSAppUsesNonExemptEncryption: NO` to `project.yml` if the app
   only uses exempt (HTTPS) encryption.

## Releasing

```bash
./scripts/release.sh
```

Build numbers default to the UTC timestamp (`YYYYMMDDHHMM`), so uploads never
collide; override with `BUILD_NUMBER=...`. Bump `MARKETING_VERSION` in
`project.yml` for a new user-facing version. Builds use
`~/Library/Developer/Xcode/DerivedData/Cue-release` to avoid the ~/Documents
codesign xattr failure.

To ship from anywhere, run the script on this Mac remotely (SSH or a remote
Claude Code session). With the API key it needs no GUI or keychain prompts
beyond the existing Apple Development identity. Distribution signing is
cloud-managed through `-allowProvisioningUpdates`.
