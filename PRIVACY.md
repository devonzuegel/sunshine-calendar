# Privacy and local data

Sunshine Calendar is a local macOS application. Calendar access is provided by EventKit, using accounts configured on the Mac. Saving, moving or deleting connected events changes those calendars and can notify guests.

## Stored on the Mac

- Calendar display settings, configured Notion task destination and completed Pomodoro sessions: local application preferences.
- Notion access tokens: macOS Keychain, accessed through the signed helper.
- Event Bank tasks: the folder selected by the user, potentially synchronized by their cloud-storage provider.
- Build outputs and developer signing credentials: local development artifacts, not repository contents.

## Network requests

Enabled weather features send forecast coordinates to the weather provider. Place lookup and address/map previews use Apple geocoding and map services. Notion requests send linked page identifiers and, when the user creates or edits a page, the corresponding content to Notion. Opening external links or directions uses the selected external service. The compact weather locator is rendered from bundled Natural Earth data.

Do not commit calendar exports, real-event screenshots, task folders, preference exports, credentials, signing keys, or personal Notion URLs. Use fictional data for examples and tests. The repository's application identifiers are public software identifiers, not credentials.
