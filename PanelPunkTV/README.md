# PanelPunk for Apple TV

The standalone build on `experiment/panelpunk-tv-java` targets tvOS 17 or newer. The TV workflow builds an unsigned device IPA and runs simulator checks. Download the `PanelPunkTV-appletvos` artifact, unzip it and sign `PanelPunkTV.ipa` for Apple TV. Keep the same bundle identifier and signing team when updating. The TV project reads some shared source files. It does not build or install an iOS app.

## Getting started

In Settings, choose BatCave or XOXO Comics under **Read directly on Apple TV**. These run locally. Suwayomi is optional and requires a trusted HTTPS server. Each direct source has its own library. If BatCave asks for verification, use **Test BatCave with iPhone**. A browser check on the phone may still leave the TV blocked.

Cinematic keeps the hero visible as you move between rows. Classic scrolls the whole page. Choose **Home Rows** to hide or move rows. In the reader, use Left and Right to turn pages or panels, Play/Pause to toggle Guided View, and Select for controls. Hold Select on an issue for bookmark and read status options.

## Apple TV Top Shelf

Keep the embedded PanelPunkTopShelf extension when signing the IPA. The app and extension need the same App Group or shared Keychain access. Open PanelPunk once and move it to the first row of the Apple TV Home Screen. Highlight the icon to see **Resume** and **New Releases**. Resume opens the saved issue and New Releases opens details.

In **Settings → Top Shelf**, choose Posters, Landscape or Full Screen and set each group to Off or 1–10 items. The defaults are two in progress and six releases. Full Screen uses a single carousel. Private Reading hides Resume. For releases, turn on Pullbox or configure Metron in **Metadata Providers**. If covers are missing, select **Refresh Top Shelf**, highlight the app again on Home, then check the last request in Top Shelf settings.

Apple TV fetches supported public artwork over HTTPS. Posters uses the original cover proportions. Apple TV may crop covers in Landscape or Full Screen. Custom covers, private servers and signed image URLs use locally prepared artwork. The request line counts the image links handed to Apple TV. Only the Home Screen can confirm that each image displayed.

## Copy a library to Apple TV

1. Use a version 3 JSON file from **Backup → Export Backup → Yomi Backup** in the existing iPhone app. Save it to Files. Keep a copy because tvOS may reclaim cached data.
2. On Apple TV, choose **Settings → Import from iPhone**. Scan the QR code with the phone on the same trusted home network. The page is served over local HTTP. The browser encrypts the upload. The code expires after five minutes.
3. Choose the JSON file, tap **Send to Apple TV** and select **Merge on TV**. The TV keeps existing positions on conflicts. Select each source to see its library.

This is a one-way copy of supported BatCave and XOXO titles, bookmarks, categories, reading status and progress. The phone receives no updates. Downloaded pages, favorites, account credentials and custom image files are outside this import. Use **Manage Library & Artwork** on a comic to upload a custom cover or title logo.

## Discovery

In **Settings → Metadata Providers**, turn on Pullbox for releases or Logo Comics for titles. VerseDB and Metron use tokens, and Comic Vine uses an API key. Enter them separately on TV. The offline Grand Comics Database index is optional. An online GCD token is separate. Credentials are stored in the TV Keychain. Using the same provider account on several devices can share its request quota.

## Reference revisions

- PanelPunk reader starting point `09d9111d1e0b538d9565604975a6eb6cf3b0bb27`.
- PanelPunk iPad `fb19de237dbf5699bc80e3d6cd1ce82addff849a`, pinned by the successful PanelPunk Local IPA run [48469436441](https://github.com/weaselman5/PanelPunk-Build/actions/runs/48469436441).
- StreamPunk tvOS `ffc74c499995f023c7e0680f66921432e82143d5`, pinned by the successful Punk-Mac tvOS run [48691279584](https://github.com/weaselman5/PanelPunk-Build/actions/runs/48691279584). The cinematic layout supplies the 68% artwork field and backdrop mask values.

## Physical TV checks

Verify signing, QR transfer, direct source access, authenticated metadata, reader focus and Guided View with a real issue. The simulator uses synthetic data for the library and reader checks. See [transfer development notes](../TVJava/transfer/README.md) for the bundled script.
