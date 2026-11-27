# Sunshine Calendar for iPhone

The iPhone and iPad companion to the Mac app: the same week grid with daylight ribbons, Mac-style event cards, the Event Bank, weather, Focus, Notion links and the command palette — rebuilt for touch.

Requires Xcode 26 and iOS 18 or later. No external packages.

## Get it onto your iPhone

Two routes. Both need your Apple Developer account signed in once.

**One-time setup (5 minutes)**

1. Open Xcode → Settings → Accounts → **+** → Apple ID, and sign in with your developer account.
2. That’s usually all: the scripts below pick up your paid team from Xcode and save it in `iOS/Config/Local.xcconfig` (ignored by Git). If you belong to several teams, create that file yourself with the Team ID from [developer.apple.com/account](https://developer.apple.com/account) → Membership details:

   ```
   SUNSHINE_DEVELOPMENT_TEAM = ABCDE12345
   ```

   Optionally set `SUNSHINE_BUNDLE_ID = com.yourname.sunshine` if `com.devon.calendarstudio.ios` is taken.

**Route A — TestFlight (no cable, nothing to enable on the phone)**

1. In [App Store Connect](https://appstoreconnect.apple.com) → Apps → **+** → New App: platform iOS, name "Sunshine Calendar" (any unused name), bundle ID from above, SKU `sunshine`.
2. Run `zsh iOS/scripts/upload-to-testflight.sh`.
3. Install **TestFlight** from the App Store on your iPhone. After a few minutes of processing, Sunshine appears there; tap Install. Repeat step 2 for updates (TestFlight builds last 90 days).

**Route B — Direct install over cable or Wi-Fi**

1. Connect the iPhone by cable, unlock it and tap **Trust**.
2. On the iPhone: Settings → Privacy & Security → **Developer Mode** → on (it restarts).
3. Run `zsh iOS/scripts/install-on-iphone.sh`. Later installs also work over Wi-Fi. Development builds stay valid for a year.

Or open `iOS/SunshineCalendar.xcodeproj` in Xcode, choose your iPhone as the destination and press Run.

## Using it

- **Grid**: swipe sideways to move through days (it settles on day boundaries); pinch to change the hour height. Choose Day, 3 Days, Week, Month or Year from the view button; More Day Counts has 2, 4, 5 and 6.
- **Create**: tap an empty time to place a “New event” card, then tap it; or touch and hold and drag to choose the duration; or tap **+**.
- **Edit**: tap an event. Touch and hold to lift it and drag to a new time or day (snaps to 15 minutes, 5 when zoomed in). After lifting, drag the round handles to resize. The bottom bar offers Edit, Copy, To Bank and Delete; every change can be undone from the toast.
- **Repeating events and guests**: you’re asked before changes, and repeating events can be saved for this event only or future events.
- **Invitations**: open the event and tap Respond to accept, decline or reply Maybe.
- **Time zones**: More → Time Zones sets the primary zone and up to two comparison ribbons (tap the zone labels above the hours for a shortcut); choose from a searchable list or a map of reference cities. In a 7-day week in portrait, only the primary ribbon is shown so days keep their width; rotate to landscape to see all ribbons.
- **Daylight**: ribbons shade night and twilight from solar position (NOAA equations, calculated on the phone), with a sun at solar noon.
- **Weather**: the Weather button toggles hourly sky, rain, wind, UV and temperatures on the grid and daily forecasts in the headings (Open-Meteo, Celsius first).
- **Event Bank**: Bank holds unscheduled tasks by category. Tap Schedule, drag the card to a time (swipe for other days) and tap Place on Calendar. “To Bank” unschedules a timed event.
- **Search & Quick Add** (magnifying glass): type “Lunch with Sam tomorrow 1pm”, “next friday”, “add Tokyo time zone”, or search event titles.
- **Focus**: Pomodoro timer with ambient rain and stream sounds that keep playing when the phone is locked; a notification arrives when a session ends. While a timer runs it appears as a Live Activity on the Lock Screen and in the Dynamic Island, like the Mac app's menu-bar timer.
- **Widgets**: add “Sunshine Agenda” to the Home Screen (small, medium, large) or Lock Screen. It shows what’s next with today’s daylight bar and sunrise/sunset, honors the calendars you’ve chosen in the app, and opens the tapped event.
- **Notion**: connect a Notion token in More → Notion to preview, edit and create linked pages from events.

## Sharing the Event Bank with the Mac

The bank uses the same record format as the Mac app. More → Bank Folder → Link a Shared Folder, and pick the Mac’s bank folder in the Files picker (for example Google Drive › My Drive › Calendar Studio › Event Bank). If your cloud provider doesn’t offer folder access in Files, move the bank to an iCloud Drive folder on the Mac (bank menu → choose folder) and link that folder here. Until you link a folder, tasks stay on the iPhone and are merged into the folder when you link it.

## Development

- `SunshineCalendar.xcodeproj` uses folder-synchronized groups: new files in `Sunshine/` are picked up automatically. Shared sounds and time-zone data are referenced from `../Resources`.
- Targets: `Sunshine` (app), `SunshineWidgetExtension` (widgets and the Focus Live Activity, sources in `SunshineWidget/`), and `SunshineUITests`. Code in `Shared/` is compiled into both the app and the extension. The app and widget share settings through the App Group `group.<bundle ID>`, which Xcode’s automatic signing registers on the first device build.
- Sample calendars appear until you grant calendar access, so the app can be explored safely.
- UI tests (`SunshineUITests`) drive the grid with real touches: move and undo, resize, day swipes, tap and long-press creation, plus EventKit move/undo/edit/delete and moving an event to the bank and scheduling it back, against the simulator’s own calendar:

  ```
  xcrun simctl privacy booted grant calendar com.devon.calendarstudio.ios
  xcodebuild test -project iOS/SunshineCalendar.xcodeproj -scheme Sunshine -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
  ```

- Debug builds accept launch arguments for checking screens, e.g. `-SunshineScenario bank` or `-SunshineScenario week,weather` with `-SunshineScrollHour 8` (see `Sunshine/App/DebugScenarios.swift`). They are not compiled into Release builds.

## Privacy

Calendar events are read and written with EventKit on the device; Sunshine has no server. Weather sends only forecast coordinates to Open-Meteo. Place search and maps use Apple services. Notion is contacted only for pages you link, with the token stored in the iPhone’s Keychain. See `../PRIVACY.md`.
