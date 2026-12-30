# FilmDeck for iPhone

A SwiftUI client for [FilmDeck](https://movies.navideck.xyz) on iOS 26 and later. Browse the service's own charts, search the service, pick a TV episode, manage saved titles, and check live channels and scores.

Every screen is native SwiftUI: Home, Browse, My Stuff, Search, title details, Profile and the player. Nothing opens the website.

## Charts

Every row on Home, the feature at its top, Browse and the picks in Search are read from the service's lists and shown in the service's order with nothing added, removed or reordered. Movies and Shows have New Releases (by release day, with the day under each title), Trending Now, Popular Favorites and Top Rated, then genre rows. Docs and Anime lead with Trending Now and sort that same chart into their themed rows. A list the service does not have has no row. Titles the service has newly checked are their own Just Added row and are never mixed into a chart. A rating of zero means not rated yet and shows no score.

Lists are read again when they are 15 minutes old, when the app comes back to the front, and on a pull. The last answer is saved on the phone. When the service cannot be reached the saved lists stay and the page says when they were saved. With nothing saved, only the built-in themed collections show, under a notice, and no row claims to be new, trending, popular or top rated. When the service itself says its charts are old, the page says that too.

## Profile

Each main page has one control in its top right: the profile button, a person mark for a guest and the account's initial once signed in. It opens one native sheet, Profile, with the account, Appearance, Report a problem and the version. Sign-in, sign-up, password reset, sync, email and password changes, sign-out and account deletion all happen inside that sheet. The sheet grows out of the button on the page that is showing and shrinks back into the same button when it is closed with Done or dragged down.

## Playback

FilmDeck's own media plays through AVFoundation. Outside sources play in a locked, video-only WebKit surface that shows no page, accepts no touches and cannot open links or popups. Both sit under one set of native glass controls: close, play and pause, 10 second jumps, scrubber, sound, subtitles, server choice and Report a problem. Drive media answers only bounded byte ranges, so the native player reads it through a loader that asks for small exact ranges, checks each answer, and slows down once a few minutes of film are loaded ahead. An outside source is always framed wider than tall, a centered 16:9 picture when the phone is upright, so it has no reason to ask for the phone to be turned. The account session is saved only in WebKit's cookie store and read from memory, so no request waits on WebKit. Live channels use AVKit for HLS. Save to Drive requests a cloud copy. It does not store a movie on the phone.

FilmDeck's own media is always tried first. The outside source has two real files for a title, Nebula and Aurora, and Automatic leaves the pick to the service. When a load of the outside source fails, the player recovers by itself from the same spot, with no failure screen in between. A page that never reached the phone, or that stopped there, is loaded once more. A page that had its full window and gave no picture, a picture that stops moving for 25 seconds, and a file that does not match the title all move to the other real file. One start makes at most three loads and never asks the same file twice for the same reason, so it cannot loop. A wrong language or a wrong identity is the service's ruling and is final. Nothing loads again once the viewer has paused or closed the player. Every load has its own page, token and number, so a late message from an earlier load is dropped, and the page on screen is always the live one. When nothing is left to try, the failure shows with Try again, Other server and Report a problem.

The service can rule a file out for one title, for example when that file has something burned into the picture. It says so in the headers of its own player page, `X-FilmDeck-Cine-Excluded` (the files it will not play) and `X-FilmDeck-Cine-Preferred` (the one it plays instead), and the player reads them from the page request it already makes. A ruled out file is never asked for. When one file is left, the server pick and Other server are not shown, because there is nothing to pick, and recovery is one fresh load of that same file. A request made before the ruling was known is answered by the service with the allowed file, and the player then reports the file that is really playing. A page that moves to the ruled out file by itself is cut off and loaded fresh once. A title with no such headers has both files open.

## Appearance

Profile offers exactly three monochrome looks: Midnight (pure black, the default), Dark (neutral charcoal) and Light. The choice is kept on the phone. There is no accent color. Red is used only for errors and the live badge. Controls that float over content, the tab bar and sheets use the system Liquid Glass. The tab bar shrinks while a page scrolls down. Sheets grow from the control that opened them, offer a compact and a tall size, and can be dragged away. Reduce Motion replaces the zoom with the plain system transition.

## Report a problem

The player (also when playback fails), each title page and Profile can send a report. A report is sent only when Send report is pressed, to the service's report address as JSON with no cookie. It holds the title, year and exact episode when there is one, the chosen reason, the words typed (up to 1,000 characters), the source name, a short line of player state and the app version. It never holds an account name, a device ID or an address. The form lists what will be sent, shows the receipt when the service stores the report, and keeps the words when sending fails.

## Tests

Unit tests in Tests cover the catalog, the service's lists (order, saved copy, lists that are missing or cannot be reached), playback addresses, the outside source's recovery plan and the player recovering from scripted failures, the service's ruling on a title's servers, the library, accounts, Drive requests, reports and themes with a recorded transport. UI tests in UITests run the app with launch arguments:

| Argument | Effect |
| --- | --- |
| `--ui-test` | Test data for every request, no saved state, a simulated player |
| `--seed-library`, `--signed-in`, `--drive` | Start with a guest library, a signed-in account, Drive requests |
| `--offline`, `--accounts-down`, `--drive-down`, `--expire-session` | Service failures |
| `--report-down`, `--player-down` | The first report, or the first playback start, fails |
| `--feeds-shift` | Every chart changes after its first answer: a title leaves Trending Now and a newer release comes out |
| `--feeds-cut` | Every list fails the second time it is asked for, then answers again |
| `--feeds-stale`, `--feeds-bare` | The service says its charts are old, or has only its first lists and says nothing about their age |
| `--player-outside=stuck,plays` | Play through a scripted outside source. Each load follows the next word: `plays`, `stuck`, `quiet`, `absent`, `stalls`, `wilts`, `dub`, `drops` or `strays` |
| `--player-excluded=aurora` `--player-preferred=nebula` | With `--player-outside`: the scripted page rules a file out for the title, in the words of the service's headers |
| `--theme-dark`, `--theme-light`, `--reduce-motion` | Start in a look, or with plain transitions |
| `--ui-live` | The real service as a guest. Every change, including reports, is refused inside the app |

FilmDeckUITests and FilmDeckLookTests use test data only. FilmDeckLookTests checks that every tab has the one profile button and nothing beside it, as a guest and signed in, and that its sheet closes by Done and by a drag; testProfileShrinksBackIntoItsButton does only that open and close, for watching the motion. FilmDeckUITests also plays through scripted outside sources that fail and then work: the player has to get to a moving picture by itself, keep its spot after a stall, stop at the viewer's choice when every load fails, and leave a paused or ruled out source alone. FilmDeckUITests checks that Home's rows are the fixture charts in their order, that a pull brings the new chart and drops what left it, and that old charts, a saved copy and the built-in collections each say what they are. FilmDeckLiveTests also reads the real lists itself and checks that Home shows exactly those titles in that order, and that New Releases is in release order and really recent. FilmDeckLiveTests play real media and never skip: Inception has to play in the native player and both episodes have to play, each with a moving clock. Every load is logged with where it failed, at the source or on the phone, and a run where the player could not recover by itself fails. These arguments exist only in debug builds.

Streams, availability and account sync depend on the hosted service. This repository contains no movies or signing credentials.

## Run on a Mac

Clone this repository with Git. With Xcode 26 installed and selected, open **Open FilmDeck.command** in the clone. The script checks the pinned XcodeGen release and creates FilmDeck.xcodeproj from project.yml. Choose the FilmDeck scheme and an iPhone simulator, then Run or Test. For a physical device, configure signing for your own team and identifier.

## Continuous integration

The manual Tests workflow builds for iPhone and runs unit and UI tests on Apple silicon. TestFlight upload is a separate manual workflow for the project maintainer. It checks for passing tests on the same main commit before signing. To configure Xcode Cloud, open the generated project in Xcode, sign in, then use Product > Xcode Cloud > Create Workflow. The post-clone script regenerates the shared scheme.
