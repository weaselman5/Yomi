# Punk apps on Apple TV

Use this reference for PanelPunk, TunePunk and BitPunk when adapting their TV layouts. The source for the TV measurements is StreamPunk revision `ffc74c499995f023c7e0680f66921432e82143d5`. PanelPunk uses the iPad landscape layout for comic-specific presentation. Keep each app's own branding, colors, actions and data.

## Home and focus

* Both layouts open with the wordmark at upper left, controls at upper right, a hero, Resume, and a preview of the next row. Cinematic is the default. In Cinematic, keep the hero in place, update it as focus moves, and advance a single row per vertical remote press. In Classic, scroll the whole page. Keep the same header and opening composition.
* Respect roughly 80 points of horizontal inset for controls. Let the scroller occupy the full screen. Reserve space for the vertical row label only at the start of its content. When cards move left, they pass over the label and continue to the screen edge. Moving back to the first card restores the label.
* Preserve each row's last focus. Up from the first row returns to the hero. A row preview is inert until the user enters that row. Avoid a rectangular focus background on a circle.
* Fade the hero behind Resume. Carry color from the artwork into the lower area with soft gradients. Keep a dark mask under text. Display individual artwork for media and a moving poster wall for navigation hubs. Stagger neighboring poster columns, move them in opposite directions at about 12 points per second, and rotate the wall by −11 degrees. Disable movement when Reduce Motion is on.
* Use round Resume artwork, an outer brand ring, a contrasting inner progress arc from twelve o'clock, and a legible position badge. On PanelPunk use red and cream, a play icon and issue/page numbers. Use circular Discover and Library cards with fanned artwork for shortcuts. Leave ordinary poster rows rectangular.

## Navigation and Roulette

* Fill the focused navigation capsule with the brand color. Use a subtle lift and glow for the Home logo. Keep both free of rectangular focus borders.
* Fade the top and bottom edges of Cinematic rows during vertical movement. Restore full opacity when focus settles.
* Let detail artwork reach the top and both sides of the display. Inset the controls and lower content independently.
* My Library uses circular shortcuts to the same destinations as the header menu. Use fanned covers from each group, a symbol for empty groups and plain captions. Keep the Roulette shortcut easy to find.
* Follow StreamPunk TV’s two-second Roulette shuffle. Show a tilted wall on the left and the selected item on the right. Dim the other covers, focus the primary action, and offer Details and Try Again. Draw from unstarted titles, exhaust the pool before repeating, and honor Reduce Motion and the sound setting.

## Typography

Use Apple's system family and default design. See `Sources/TVType.swift`. The StreamPunk TV wordmark uses a 46-point icon, 8-point gap, 25-point black weight with 0.4 tracking and a 255 × 62 frame. Use the app's accent for PUNK. Keep any actual title logos in their own artwork.

| Use | Size in points | Weight |
| --- | ---: | --- |
| Hero fallback | 48 | Black |
| Page heading | 40 | Semibold |
| Section | 34 | Semibold |
| Title | 29 | Medium |
| Synopsis | 27 | Regular |
| Action | 26 | Semibold |
| Poster and circle captions | 25 | Medium or semibold |
| Metadata | 23 | Regular |
| Hero label | 20 | Semibold, tracking 2.4 |

## Browsing and details

Put results on the left and persistent filters on the right. Selecting a filter updates the grid in place. Keep a clear focus indicator and a way to return to all results.

For details, combine an ambient backdrop with uncropped cover art. Make the primary action prominent and use compact secondary controls. Keep the synopsis readable, then show the items in the collection and a horizontal You May Also Like row. PanelPunk numbers issue covers and keeps read and bookmark actions on long press. Adapt those actions to the media type in each app.

## Verification before shipping

1. Check both layouts with no history, one item and multiple screens of items. Verify both horizontal edges and focus restoration, including after returning from a detail screen.
2. Check high-contrast and pale covers, absent metadata, long titles, missing artwork, and Reduce Motion.
3. Check the wall while changing categories. Confirm the visible text, artwork and destination agree.
4. Test a detail page, the first and last item, long press, recommendations, and return from playback or reading.
5. Compare the TV changes against the starting revision. Keep other apps and mobile builds independent.
