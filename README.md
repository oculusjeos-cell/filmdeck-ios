# FilmDeck for iPhone

A SwiftUI client for [FilmDeck](https://movies.navideck.xyz) on iOS 26 and later. Browse the service's own charts, search the service, pick a TV episode, manage saved titles, download films from FilmDeck's Drive to watch with no network, and check live channels and scores.

Every screen is native SwiftUI: Home, Browse, My Stuff, Search, title details, Profile and the player. Nothing opens the website.

## Charts

Every row on Home, Browse and the picks in Search are read from the service's lists and shown in the service's order with nothing added, removed or reordered. Movies and Shows have New Releases (by release day, with the day under each title), Trending Now, Popular Favorites and Top Rated, then genre rows. Docs and Anime lead with Trending Now and sort that same chart into their themed rows. A list the service does not have has no row. Titles the service has newly checked are their own Just Added row and are never mixed into a chart. A rating of zero means not rated yet and shows no score.

Lists are read again when they are 15 minutes old, when the app comes back to the front, and on a pull. The last answer is saved on the phone. When the service cannot be reached the saved lists stay and the page says when they were saved. With nothing saved, only the built-in themed collections show, under a notice, and no row claims to be new, trending, popular or top rated. When the service itself says its charts are old, the page says that too.

## Home feature

The feature at the top of each Home tab is short, so the first row of posters shows under it, and holds six titles to swipe through. It does not turn by itself. With no history on the phone it is the head of that tab's chart. Otherwise it is chosen on the phone for the library that is showing, from that tab's own charts: titles like what was watched (finished counts 1.0, unfinished 0.8 and less for a false start, saved 0.5, fading over 120 days to a quarter, with repeat viewing counting up to double), by the genres they share weighted toward the rarer ones, the same tab and kind, and the era. Position in the charts, new releases, rating and a tiebreak that changes each day are blended in, and the six are spread across tastes. Watched, in progress, saved and unreleased titles are never featured. The picks are rebuilt when the profile, the library or the charts change. Nothing about the library leaves the phone for this.

## Continue Watching

A Continue Watching card on Home, and a row of My Stuff, Continue, opens the title's page wherever it is tapped: the picture, the progress line, the words or the chevron at the end of a row. Nothing in Continue Watching starts the player by itself. Resume on the page plays the exact episode or movie from where it stopped, and another episode can be chosen there first. The page shows where the title stands and has Remove, which takes the title out of Continue Watching with every episode of a show, and leaves History, Saved and downloads alone. The removal is sent to the account as one exact change per episode, so it holds on every device and after a restart, and Undo brings it back. Watching the title again puts it back.

## Drive and downloads

My Stuff, Drive lists what FilmDeck's shared Drive holds, the same for a guest and for every account, followed by this phone's own requests that are not ready yet. A title's page has one Download button with two choices: This Device, which plays with no network, and Google Drive, which asks the service for a cloud copy that needs the internet to play. A title that is not in the Drive has to be saved there first, and the app asks before it does that.

A download to the phone copies the Drive's MP4 in bounded byte ranges, checks every answer, and can be cancelled, retried and picked up again where it stopped. One title downloads at a time, while the app is open. The file is kept in the app's own storage, out of device backups, and plays in the native player with no request to the service, also after a restart. Removing a download takes only the copy on the phone. No address of a Drive file is ever stored.

Profile, Storage shows what FilmDeck uses on the phone: downloads, cache and free space, each download with a way to remove it, and Clear Cache, which empties saved pictures, web caches and temporary files and keeps downloads, the library and the sign-in.

## Title sheet

Every title opens in one native sheet at full height, from Home, search, My Stuff, Continue Watching, Drive, related rows and the Loserboard. It grows out of the card that was tapped and shrinks back into that same card, also when the title shows twice on a page. It closes by its close button or a drag. Cast, director, related titles and episodes open inside the same sheet, and the player covers it and returns to it. Reduce Motion replaces the zoom with the plain system transition.

## Loserboard and watch time

The Loserboard lists viewers by watch time with the same pages, groups and categories as the site. A viewer who shares history shows every title with where it stopped: finished, part way with time and percent, or watched with no known position. A private viewer shows totals only. Sharing is a switch in Profile. When it changed on another device the app shows the current setting and waits for a new choice; it never turns sharing back on by itself.

Signed in, time actually played is counted in FilmDeck's player and on the outside source, partial plays and rewatches included, and is sent when playback stops, the app leaves the screen or the player closes. A guest is never counted. One device counts at a time for an account.

## Search and sync

Search keeps the fast title search and adds filters: actor, director, genre, years, movie or show, rating and order, with Surprise me opening a title's sheet without playing. Signed in, the library, Continue Watching with measured positions, watched marks for an episode or a whole season, caption and audio choices, and new episode alerts follow the account between the app and the site. Downloads stay on the phone. Profile also has Request a title and About FilmDeck, which shows the contact address the site's own page gives, read when the page opens and never kept in the app.

In the player, a file that carries English sound and another language offers Sub and Dub. The choice is kept for that title on the account, the site reads the same one, and a file with one language offers and claims nothing. A title's page offers Copy YouTube trailer link when the service names a trailer: the link is copied, and nothing is opened or embedded. Under Live, News shows each channel's lean as the site's guide gives it, always as a named rater's view of the brand's online coverage with its scope, source and the rater's credit, or the reason there is none.

## Profile

Each main page has one control in its top right: the profile button, a person mark for a guest and the account's initial once signed in. It opens one native sheet at full height, Profile, with the account, Appearance, Storage, Report a problem and the version. Sign-in, sign-up, password reset, sync, email and password changes, sign-out and account deletion all happen inside that sheet. The sheet grows out of the button on the page that is showing and shrinks back into the same button when it is closed with Done or dragged down.

## Staying signed in

Closing the app never signs anyone out. The session FilmDeck's service issues at sign-in is kept in the iPhone's Keychain, on this device only: it is not synced to iCloud and does not move to another phone. No password is ever stored. At launch the account it belongs to shows at once and the service is asked to confirm it. A session the service calls persistent has no end date on the phone, however long the app stays closed. Only three things end one: signing out, deleting the account, or the service answering that the session itself is no longer good. A failed or slow request, no network, a Keychain that cannot be read before the first unlock and the app going to the background end nothing. After a sign-out the session is erased and is never used again, also when the erase could not finish at the time. A session from an older service that was not persistent is dropped at the end date that service gave it. An earlier version kept the session in WebKit alone; the first launch of this one takes it from there and keeps it in the Keychain once the service has confirmed it. Because the Keychain outlives the app, a session that was never signed out is still there after the app is deleted and installed again on the same iPhone.

When an account is already signed in on as many devices as it can be, the service refuses the sign-in and signs nothing out. The form then asks, and only a viewer who chooses to signs in here by signing out the device that has been signed in longest. Not now leaves every device as it was.

## Playback

FilmDeck's own media plays through AVFoundation. Outside sources play in a locked, video-only WebKit surface that shows no page, accepts no touches and cannot open links or popups. Both sit under one set of native glass controls: close, play and pause, 10 second jumps, scrubber, sound, subtitles, server choice and Report a problem. Drive media answers only bounded byte ranges, so the native player reads it through a loader that asks for small exact ranges, checks each answer, and slows down once a few minutes of film are loaded ahead. An outside source is always framed wider than tall, a centered 16:9 picture when the phone is upright, so it has no reason to ask for the phone to be turned. The video surface reads the account session from WebKit's cookie store, which holds a copy; requests read it from memory, so none waits on WebKit. Live channels use AVKit for HLS. A title downloaded to the phone plays from its file, and the service is asked only when that file cannot play.

FilmDeck's own media is always tried first. The outside source has two real files for a title, Nebula and Aurora, and Automatic leaves the pick to the service. When a load of the outside source fails, the player recovers by itself from the same spot, with no failure screen in between. A page that never reached the phone, or that stopped there, is loaded once more. A page that had its full window and gave no picture, a picture that stops moving for 25 seconds, and a file that does not match the title all move to the other real file. One start makes at most three loads and never asks the same file twice for the same reason, so it cannot loop. A wrong language or a wrong identity is the service's ruling and is final. Nothing loads again once the viewer has paused or closed the player. Every load has its own page, token and number, so a late message from an earlier load is dropped, and the page on screen is always the live one. When nothing is left to try, the failure shows with Try again, Other server and Report a problem.

The service can rule a file out for one title, for example when that file has something burned into the picture. It says so in the headers of its own player page, `X-FilmDeck-Cine-Excluded` (the files it will not play) and `X-FilmDeck-Cine-Preferred` (the one it plays instead), and the player reads them from the page request it already makes. A ruled out file is never asked for. When one file is left, the server pick and Other server are not shown, because there is nothing to pick, and recovery is one fresh load of that same file. A request made before the ruling was known is answered by the service with the allowed file, and the player then reports the file that is really playing. A page that moves to the ruled out file by itself is cut off and loaded fresh once. A title with no such headers has both files open.

## Appearance

Profile offers exactly three monochrome looks: Midnight (pure black, the default), Dark (neutral charcoal) and Light. The choice is kept on the phone. There is no accent color. Red is used only for errors and the live badge. Controls that float over content, the tab bar and sheets use the system Liquid Glass. The tab bar shrinks while a page scrolls down. Sheets grow from the control that opened them, and can be dragged away. Profile always opens at full height. Reduce Motion replaces the zoom with the plain system transition.

## Report a problem

The player (also when playback fails), each title page and Profile can send a report. A report is sent only when Send report is pressed, to the service's report address as JSON with no cookie. It holds the title, year and exact episode when there is one, the chosen reason, the words typed (up to 1,000 characters), the source name, a short line of player state and the app version. It never holds an account name, a device ID or an address. The form lists what will be sent, shows the receipt when the service stores the report, and keeps the words when sending fails.

## Tests

Unit tests in Tests cover the catalog, the service's lists (order, saved copy, lists that are missing or cannot be reached), playback addresses, the outside source's recovery plan and the player recovering from scripted failures, the service's ruling on a title's servers, the library, leaving Continue Watching, the featured picks, accounts, Drive requests, the shared Drive list, downloads (ranges, dropped connections, a replaced file, low space, removal), storage, a downloaded file playing with no network, reports and themes with a recorded transport. UI tests in UITests run the app with launch arguments:

| Argument | Effect |
| --- | --- |
| `--ui-test` | Test data for every request, no saved state, a simulated player |
| `--seed-library`, `--signed-in`, `--drive` | Start with a guest library, a signed-in account, Drive requests |
| `--drive-shared`, `--drive-old` | The shared Drive holds three titles, each a ten second sound file, or the service is from before the shared list |
| `--drive-slow`, `--drive-full`, `--keep-downloads` | Slow Drive media, almost no free space, or keep downloads from the last launch |
| `--offline`, `--accounts-down`, `--drive-down`, `--expire-session` | Service failures |
| `--keep-session`, `--forget-session` | Keep the session in a Keychain item of the test's own, so the app can be closed and opened again, or erase that item first |
| `--session-expired`, `--auth-trouble` | The service no longer knows any session, or its account check fails without ending one |
| `--legacy-session`, `--idle-days=31` | A service whose sessions end after thirty days, or open as if the app had been closed that many days |
| `--session-limit` | The account is signed in on as many devices as it can be |
| `--report-down`, `--player-down` | The first report, or the first playback start, fails |
| `--feeds-shift` | Every chart changes after its first answer: a title leaves Trending Now and a newer release comes out |
| `--feeds-cut` | Every list fails the second time it is asked for, then answers again |
| `--feeds-stale`, `--feeds-bare` | The service says its charts are old, or has only its first lists and says nothing about their age |
| `--player-outside=stuck,plays` | Play through a scripted outside source. Each load follows the next word: `plays`, `stuck`, `quiet`, `absent`, `stalls`, `wilts`, `dub`, `drops` or `strays` |
| `--player-excluded=aurora` `--player-preferred=nebula` | With `--player-outside`: the scripted page rules a file out for the title, in the words of the service's headers |
| `--theme-dark`, `--theme-light`, `--reduce-motion` | Start in a look, or with plain transitions |
| `--ui-live` | The real service as a guest. Every change, including reports, is refused inside the app |

FilmDeckUITests and FilmDeckLookTests use test data only. FilmDeckLookTests checks that every tab has the one profile button and nothing beside it, as a guest and signed in, that its sheet opens at full height every time, and that it closes by Done and by a drag; testProfileShrinksBackIntoItsButton does only that open and close, for watching the motion. FilmDeckUITests also plays through scripted outside sources that fail and then work: the player has to get to a moving picture by itself, keep its spot after a stall, stop at the viewer's choice when every load fails, and leave a paused or ruled out source alone. FilmDeckUITests checks that Home's rows are the fixture charts in their order, that a pull brings the new chart and drops what left it, and that old charts, a saved copy and the built-in collections each say what they are. It checks that the feature is short with the first row showing, that it follows the library that is showing, that a Continue Watching card and a Continue row open the title's page from taps at many points of the screen and never start the player, that Remove holds, the Download choices, and a download that is cancelled, retried, played with no network after a restart and removed, with Storage counting it. FilmDeckLiveTests also reads the real lists itself and checks that Home shows exactly those titles in that order, and that New Releases is in release order and really recent. It reads the shared Drive list the same way and checks that the Drive page shows it, without downloading anything. FilmDeckLiveTests play real media and never skip: Inception has to play in the native player and both episodes have to play, each with a moving clock. Every load is logged with where it failed, at the source or on the phone, and a run where the player could not recover by itself fails. These arguments exist only in debug builds.

Streams, availability and account sync depend on the hosted service. This repository contains no movies or signing credentials.

## Run on a Mac

Clone this repository with Git. With Xcode 26 installed and selected, open **Open FilmDeck.command** in the clone. The script checks the pinned XcodeGen release and creates FilmDeck.xcodeproj from project.yml. Choose the FilmDeck scheme and an iPhone simulator, then Run or Test. For a physical device, configure signing for your own team and identifier.

## Continuous integration

The manual Tests workflow builds for iPhone and runs unit and UI tests on Apple silicon. TestFlight upload is a separate manual workflow for the project maintainer. It checks for passing tests on the same main commit before signing. To configure Xcode Cloud, open the generated project in Xcode, sign in, then use Product > Xcode Cloud > Create Workflow. The post-clone script regenerates the shared scheme.
