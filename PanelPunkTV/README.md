# PanelPunk for Apple TV

This native tvOS 17 target lives on the `feature/panelpunk-tvos` branch. The iPad project is independent. Build the device target on Punk-Mac through the PanelPunk-Build `PanelPunk Local tvOS IPA` workflow. The workflow pins the source SHA, builds for arm64 Apple TV, checks the Mach-O and bundle platform, and publishes a versioned sideload package and build log. The installer must sign the package.

## Source and reading

In Settings, enter the HTTPS address of a Suwayomi server you are authorized to use. HTTP Basic credentials are optional and are stored in Keychain. Choose a source exposed by the server. Catalog search, issue lists and page delivery use the same REST paths and ID conventions as the iPad Suwayomi adapter. The target requires a reachable server with a trusted TLS certificate. The initial release supports a single configured server at a time.

Open a comic, select an issue, then use Left and Right to turn pages or panels. Select or Play/Pause opens reader controls. Back closes the controls or exits the reader. Directional inputs pan when zoomed. Fit to Width uses Up and Down to pan and Left and Right to turn pages at the default zoom. Reader Settings saves the default mode. Resume records include the source comic and issue identifiers and persist locally.

## Reference revisions

- PanelPunk reader starting point `09d9111d1e0b538d9565604975a6eb6cf3b0bb27`.
- PanelPunk iPad `fb19de237dbf5699bc80e3d6cd1ce82addff849a`, pinned by the successful PanelPunk Local IPA run [48469436441](https://github.com/weaselman5/PanelPunk-Build/actions/runs/48469436441).
- StreamPunk tvOS `ffc74c499995f023c7e0680f66921432e82143d5`, pinned by the successful Punk-Mac tvOS run [48691279584](https://github.com/weaselman5/PanelPunk-Build/actions/runs/48691279584). The cinematic layout supplies the 68% artwork field and backdrop mask values.

## Scope and device validation

The Apple TV target uses Suwayomi as its reading source. The iPad Keiyoushi bridge requires `MExtensionServer.jar` and `OpenJDKRuntime.framework`; direct BatCave and XOXO were not enabled on tvOS. Test server-side extensions only through a configured, authorized source. No live server or physical Apple TV was available in the build session.

Physical-device checks include package signing and install, authenticated content and direct issue selection, loading and retry, Select and Back focus, zoom and panning, Guided View across page boundaries, landscape splash art, paired pages, and Resume after a relaunch.

Deferred work includes ComicVine and Metron metadata integration and category filters, title-logo and artwork matching, advanced shelf layout and customization, iPad CloudKit synchronization, My Lists, Punk Roulette, and Top Shelf.
