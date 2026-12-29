# New photos

Prefix: `PHOTOS`. Owner docs: [design/one-look.md](../design/one-look.md), [design/files.md](../design/files.md) § "Thumbnails (S6)", [PROTOCOL.md](../PROTOCOL.md) § "Phone files", [UX.md](../UX.md) §3. Decided by the maintainer in #496 and #514. Last reviewed: 2026-12-27, against build 0.1.0.

## Purpose

The picture taken a moment ago, on the Mac without touching the phone. The Mac window's catch-up page ([deck.md](deck.md)) shows the newest photos and screenshots of the phone in use under **Just taken**; a click opens one, a drag takes it into another app or folder. Browsing every file stays with the Finder location ([files.md](files.md)).

## User stories

| ID | Priority | Story |
|---|---|---|
| PHOTOS-S1 | P1 | As a person at the Mac, I want the photo I just took to be there, so that I can use it without picking up the phone. |
| PHOTOS-S2 | P1 | As a person, I want to drag it straight into a mail, a chat or a folder and get the original, so that nothing is lost on the way. |
| PHOTOS-S3 | P1 | As a person, I want none of my photos on the Mac until I say so, and all of them gone when I change my mind. |

## Requirements

| ID | Requirement (EARS) | Proof |
|---|---|---|
| PHOTOS-1 | WHILE a phone's **New photos** switch (settings.md SET-DEV-30) is off, as it is until the person turns it on, THE Mac SHALL ask that phone for nothing on behalf of this surface and SHALL show no trace of it; turning it off SHALL also stop an original on its way. | K2 `NewPhotosMachineTests` `[PHOTOS-1]`, `NewPhotosShelfTests` `[PHOTOS-1]`, `NewPhotosSwitchTests.testOffAsksThePhoneForNothingAndOnReachesIt` (a fake phone hears nothing about these folders) |
| PHOTOS-2 | THE Mac SHALL hold the newest 12 pictures that were at most 7 days old when the phone was last looked at, the newest first, by the file's modification time, from the camera's folder (`DCIM/Camera`) and the screenshots' (`Pictures/Screenshots`, or `DCIM/Screenshots` where the phone keeps them there) and from no other album or subfolder; a file whose name is not an image's, a video, and an SVG drawing SHALL NOT count; a folder the phone lacks SHALL be no error. THE page SHALL show the newest four of them, as large as its column lets them be; a single one SHALL take the whole column. | K2 `NewPhotosMachineTests.testOnlyTheNewestTwelveOfTheLastSevenDays`, `testOnlyTheCameraAndTheScreenshots`, `NewPhotosShelfTests.testALookListsOnlyTheTwoAlbumsAndKeepsTheNewestPictures` |
| PHOTOS-3 | THE Mac SHALL look at the folders and fetch thumbnails only WHILE the switch is on, the phone is online and the catch-up page is in view (its window not closed, not minimised and not wholly covered; All Apps does not count: DECK-37's rule); WHEN the page goes out of view THE Mac SHALL stop watching and SHALL cancel the thumbnails it still waits for; a thumbnail SHALL be the phone's `fs.thumb` at 512 px, asked once per version of a picture, through Finder's queue of three at a time (FILES-25) with its 8 s limit (FILES-29). | K2 `NewPhotosMachineTests` `[PHOTOS-3]` (every phase in and out of view), `NewPhotosShelfTests` `[PHOTOS-3]`, `WindowInViewTests` |
| PHOTOS-4 | THE listing and the thumbnails SHALL be kept in memory only and SHALL go WHEN the window closes, the app quits, the phone in use changes or the switch goes off, and a thumbnail SHALL go with its picture; an answer that arrives after that SHALL bring nothing back. | K2 `NewPhotosMachineTests` `[PHOTOS-4]`, `NewPhotosShelfTests.testTheThumbnailsGoWithTheWindowThePhoneAndTheSwitch`, `testALateAnswerNeverBringsPhotosBack`, `testAPhotoDeletedOnThePhoneTakesItsThumbnailAlong`, `WindowInViewTests.testAClosingWindowSaysSoOnce` |
| PHOTOS-5 | WHEN the person clicks a picture THE Mac SHALL fetch its original once (`fs.read` with its etag, size and SHA-256 checked, FILES-7), SHALL show that it is on its way, and SHALL open it in the app the Mac uses for that type; IF it does not come THEN nothing SHALL open and the banner SHALL say "Couldn't get that photo from the phone."; the opened copy SHALL sit in a temporary folder, which a launch removes once it is 24 h old. No original SHALL be fetched before the pointer rests on its picture (PHOTOS-6). | K2 `NewPhotosShelfTests.testAClickFetchesTheOriginalOnceAndOpensIt`, `testAnOriginalThatDoesNotComeOpensNothingAndSaysSo`, `testTurningItOffStopsAnOriginalAndClosingTheWindowDoesNot`; review of the tile's click |
| PHOTOS-6 | WHEN the person drags a picture out THE Mac SHALL carry it as a square and SHALL hand over the original under its own name: as a file when it is on the Mac already, and else as a promise of its type, written where it was dropped. WHEN the pointer rests on a picture of at most 40 MB for 150 ms THE Mac SHALL fetch its original into a temporary folder, once, saying nothing when it does not come; each click or drag SHALL take a copy of that file of its own, and the fetched one SHALL be deleted with the thumbnails (PHOTOS-4); the square SHALL hang from the point that was pressed however fast the pointer moves, a press in a window behind another SHALL drag at once, and a drag nothing took SHALL end at once, so that the next one can start; it SHALL NOT hand over the thumbnail. | K2 `NewPhotosShelfTests.testADragPromisesTheOriginalUnderItsOwnName`, `testADragLeavesTheAppAndIsSquare`, `testEveryDragOfAPreparedOriginalIsAFileOfItsOwn`, `testADragStartsFromItsPress`, `testAClickJoinsTheOriginalOnItsWay`; the real drag into Finder and Mail: **untested** (needs a person's pointer) |
| PHOTOS-7 | THE surface SHALL only read: it SHALL send no write, move, delete or attribute change, and a picture let go over the Mac window or Phone Mirror, away from an app (PHOTOS-13), SHALL be refused without lighting it, because that drop would only write a copy to the phone. | K2 `NewPhotosShelfTests` `[PHOTOS-7]` (no write request), `DragTargetHighlightTests.testAPhotoOfThePageGoesToAnAppOnly`, `testADragThatOffersNothingIsRefusedAtEveryStep` |
| PHOTOS-8 | WHILE the page is in view THE Mac SHALL watch the folders (`fs.watch`), SHALL compare them by `fs.digest` when the page comes into view and at each change, and SHALL list only a folder whose digest moved, so that a new photo appears by itself; one look SHALL run at a time and any number of changes meanwhile SHALL be one more. The phone holds one set of watched folders per session, so a folder that Finder (FILES-12) and this surface both want SHALL stay watched until neither does, and each SHALL hear only of the folders it wants. | K2 `NewPhotosMachineTests.testOneLookAtATimeAndAChangeMeanwhileIsOneMore`, `NewPhotosShelfTests.testANewPhotoAppearsByItself`, `testAFolderThatDidNotMoveIsNotListedAgain`, `testAFolderFinderHasOpenStaysWatched`, `testARefusedWatchHoldsNothing` |
| PHOTOS-9 | WHILE nothing is known yet, no picture is new enough or the phone is away THE page SHALL show no section, no heading and no gap; WHEN the phone comes back THE Mac SHALL look again; IF the phone refuses its folders THEN the section SHALL say "The phone won't show its photos." and nothing else; a look that got no answer SHALL change nothing. | K2 `NewPhotosMachineTests` `[PHOTOS-9]`, `NewPhotosShelfTests.testARefusalAndALostLook`, `NewPhotosSwitchTests` `[PHOTOS-9]`; review of `JustTaken` |
| PHOTOS-10 | EACH photo and screenshot SHALL sit in one gentle expressive shape that stays its own, never the circle, with an edge in the ink; under the pointer, WHILE it has the keyboard focus and while its original is on its way, it SHALL open into a rounded square, which shows all of it; the focus SHALL be a second line in the ink around that square, never the system's ring, which goes round the cut-off picture; one whose thumbnail is still on its way, or that the phone cannot make (`fs_no_thumb`), SHALL show the photo symbol and still open and drag; VoiceOver SHALL read "Photo" or "Screenshot", when it was taken and what a press does, and the picture SHALL have no help tag, because what can be done with a picture is known. | K2 `NewPhotosShelfTests.testAPhotoKeepsOneShapeAndNeverTheCircle`, `testAPictureWithoutAThumbnailIsNotAskedTwice`; review of `PhotoTile` |
| PHOTOS-11 | THE Mac SHALL log counts, sizes and error codes only, never a file name or path. | K2 `NewPhotosShelfTests.testLogLinesCarryNoNameAndNoPath`; `scripts/check-rules.sh` R-PRIV-1 |
| PHOTOS-12 | A secondary click on a picture SHALL open a menu with the Finder's verbs in its order: **Open**, **Open With** (the Mac's own choice first, then the other apps for that type), **Quick Look**, **Copy** (the file and the picture), **Save to Downloads** (under its name, or the next free one, never over a file), **Share…**, and, apart from them, **Send from Phone…** (SHARE-37); Space SHALL show Quick Look for the picture the keyboard is on, else the one under the pointer, and Return SHALL open the one the keyboard is on (PHOTOS-5). EACH but the last SHALL fetch the original as a click does (PHOTOS-5), and none SHALL change anything on the phone, so there is no Delete. | K2 `NewPhotosShelfTests.testCopyAndSaveHandOverTheOriginal`, `testAMenuVerbWaitsForTheOriginal`, `testASecondaryClickIsTheMenus`, `testTheKeyboardsPhotoComesBeforeThePointers`; review of `PhotoMenu` and `GridNavigator` |
| PHOTOS-13 | WHEN a picture is dropped on an app in the Mac window (its icon in the last line) or on an app's own or picked-up window THE Mac SHALL fetch its original and share it with that app exactly as a file from the Mac (SHARE-27, SHARE-17), the copy that sharing saves on the phone included. WHILE it is dragged the page SHALL stay as it is, a dotted edge SHALL show the apps as the area that takes it, and the buttons beside them SHALL dim; over an app that area SHALL fill a little and the icon SHALL lift with its name over it, and it SHALL stay lifted after the drop until its window has the file. | K2 `NewPhotosShelfTests.testAnAppInContiguaGetsTheOriginal`, `DragTargetHighlightTests.testAPhotoOfThePageGoesToAnAppOnly`, `DeckDropPillTests`; the real drag: **untested** (needs a person's pointer) |

## States and events

`NewPhotosMachine` (`macos/Sources/ContiguaCore/NewPhotos.swift`) is pure: `(state, event) -> (state, actions)`. Beside the phase it holds whether the page is in view, which phone is in use, and the look: idle, running, or running with one more to do. "Look" below starts only for a page in view.

| Phase | Event | Result |
|---|---|---|
| off | on, phone away / on, phone online | offline / loading: look |
| off | anything else | off: ignored |
| any but off | switch off | off: stop, drop the thumbnails, stop the originals |
| any | another phone in use | as from off for that phone, after dropping everything of the last one |
| offline | phone online | loading: look |
| loading, none, showing, denied | phone away | offline: stop; the thumbnails stay in memory |
| loading, none, showing, denied | page in view / out of view | unchanged: look / stop |
| off, offline | page in view / out of view | unchanged: noted for later |
| loading, none, showing, denied | window closes | loading: stop, drop the thumbnails |
| offline | window closes | offline: drop the thumbnails |
| loading, none, showing, denied | a folder moved | unchanged: look, or one more after the running one; out of view, ignored |
| loading, none, showing, denied | the look found pictures / none | showing / none: fetch the missing thumbnails, drop the others |
| loading, none, showing, denied | the look was refused (`fs_denied`) | denied: drop the thumbnails |
| loading, none, showing, denied | the look got no answer | unchanged |
| any, no look running | a look's end | ignored |

## Phone count and connection

| Situation | The page shows |
|---|---|
| 0 phones | No catch-up page (DECK-17). |
| 1 phone | That phone's new photos. |
| 2+ phones | Those of the phone in use only; each phone has its own switch, and the title menu (DECK-30) changes the phone. |
| Connecting, offline | No section (PHOTOS-9). |
| A phone that refuses its folders | One line (PHOTOS-9). |

## Conventions

| Convention | Answer |
|---|---|
| CONV-MAC-01 | n/a: no search of its own |
| CONV-MAC-02 | n/a: no window and no key of its own |
| CONV-MAC-03 | applies: each picture is a button, reached by Tab after everything in Waiting for you; Return opens it and Space is Quick Look (PHOTOS-12) |
| CONV-MAC-04 | n/a: no text field |
| CONV-MAC-05 | n/a: one size |
| CONV-MAC-06 | n/a: no shortcut |
| CONV-MAC-07 | n/a: no shortcut |
| CONV-MAC-10 | n/a: not in the menu bar panel |
| CONV-MAC-11 | n/a: part of the one Mac window |
| CONV-MAC-12 | n/a: part of the one Mac window |
| CONV-MAC-13 | applies: the context menu uses the Finder's words, "…" only on Share and Send from Phone (PHOTOS-12) |
| CONV-MAC-14 | applies: a fixed column beside Waiting for you that scrolls, at the smallest window too |
| CONV-MAC-15 | applies: PHOTOS-4 (closing the window forgets the photos, the app keeps running) |
| CONV-MAC-16 | applies: PHOTOS-6; PHOTOS-7 (Contigua's own windows refuse the drag quietly: the photo is on the phone already) |
| CONV-MAC-20 | applies: the state's colour and ink, the same in light and dark (DECK-14) |
| CONV-MAC-21 | applies: PHOTOS-10 |
| CONV-MAC-22 | applies: the press animation goes with Reduce Motion; there is no glass |
| CONV-MAC-23 | applies: PHOTOS-10 (an original on its way is said, not only drawn) |
| CONV-MAC-24 | n/a: no notification and no macOS permission |
| CONV-MAC-25 | applies: a picture brightens under the pointer and shrinks a little while pressed |
| CONV-MAC-26 | applies: the page's own inset; 8 pt between pictures, as under its heading |
| CONV-AND-01 | n/a: no phone navigation |
| CONV-AND-02 | n/a: no phone-side UI |
| CONV-AND-03 | n/a: the phone's server reads the folders with the access it already has for phone files |
| CONV-AND-04 | applies: PHOTOS-7 (nothing on the phone changes); a thumbnail never wakes the screen (FILES-28) |
| CONV-PD-01 | applies: the table above |
| CONV-PD-02 | applies: PHOTOS-9 |
| CONV-PD-03 | applies: PHOTOS-5 (an original on its way shows as such until the phone's bytes are checked) |
| CONV-PD-04 | n/a: no slider or live toggle |
| CONV-PD-05 | applies: PHOTOS-11 |
| CONV-PD-06 | applies: PHOTOS-3 and PHOTOS-8 (nothing runs out of view; thumbnails and originals ride the bulk lane, below video) |
| CONV-PD-07 | applies: **Just taken** is the section, **New photos** the switch |
| CONV-PD-08 | applies: the table above |
| CONV-PD-09 | applies: PHOTOS-5 and PHOTOS-10 |

## Assumptions

- `fs.list` answers in name order, so finding the newest means listing the whole folder: about 150 bytes a file, in pages of 1000. The digest keeps that to the first look and to a folder that changed, which is why no wire message was added.
- The modification time of a camera's file is when it was taken.

## Non-goals

- A gallery, an album picker, videos or older photos: Finder shows every file (files.md).
- Deleting, renaming, editing or marking a photo.
- A copy kept on the Mac, or an automatic import.
- A switch, tile or notice in the phone app (#514).

## Open questions

None.
