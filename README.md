# FilmDeck for iPhone

A SwiftUI client for [FilmDeck](https://movies.navideck.xyz) on iOS 26 and later. Browse the bundled catalog, search the service, pick a TV episode, manage saved titles, and check live channels and scores.

The app uses AVKit for live HLS and an isolated WebKit view for the FilmDeck movie player, account controls and Drive requests. Save to Drive requests a cloud copy. It does not store a movie on the phone. Streams, availability and account sync depend on the hosted service. This repository contains no movies or signing credentials.

## Run on a Mac

Clone this repository with Git. With Xcode 26 installed and selected, open **Open FilmDeck.command** in the clone. The script checks the pinned XcodeGen release and creates FilmDeck.xcodeproj from project.yml. Choose the FilmDeck scheme and an iPhone simulator, then Run or Test. For a physical device, configure signing for your own team and identifier.

## Continuous integration

The manual Tests workflow builds for iPhone and runs unit and UI tests on Apple silicon. TestFlight upload is a separate manual workflow for the project maintainer. It checks for passing tests on the same main commit before signing. To configure Xcode Cloud, open the generated project in Xcode, sign in, then use Product > Xcode Cloud > Create Workflow. The post-clone script regenerates the shared scheme.
