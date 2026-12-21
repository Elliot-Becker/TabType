# TabType design

Opening TabType brings up Dashboard after Accessibility is granted. Launching at login keeps the workspace in the background. The menu bar offers Dashboard and Settings separately. Command-comma returns to the last pane visited outside Dashboard.

Dashboard starts with Settings collapsed. A direct pane link opens that pane immediately. Closing the workspace clears its search, temporary disclosure state and pending navigation. Keep the menu bar engine available after the last window closes. Quit closes both workspace and welcome windows before waiting for inference to finish.

Keep Dashboard, Statistics and Personalization above the Settings disclosure. Separate Writing, Access & privacy, and Support with fine rules and give each group a spoken name. Expand in place from the top over 280 ms. The chevron follows the reveal. Reduce Motion makes this change immediate. Search includes collapsed groups. Keep the interactive writing sample at the end of Setup.

## Dashboard

Show completed words and accepts since the last reset, plus typical response time for up to 500 recent suggestions. One accept means one action, including each word taken separately. Use the illustrated banner for the model state and its most useful action. Give it a solid background when Increase Contrast is enabled.

Offer seven and thirty local calendar days. Show the selected day's counts on hover or keyboard selection. Preserve the distinction between an untracked date and zero activity. Start daily counts with the first event, keep existing lifetime totals, and clear both from Statistics. Daily history contains dates and counts only.

## Appearance

Use a single system accent, monochrome icons, semantic system surfaces, and native controls. Group navigation by task, provide pane search, and give every pane a concise purpose. Keep keyboard navigation, pane restoration, Command-comma access, and all existing settings. Avoid rainbow icon tiles and decorative gradients. Privacy descriptions must distinguish local inference, retained writing, optional encrypted sync, Accessibility conversation reads, and screenshot opt-ins.

Use the current macOS menu font as the base for `InterfaceFont`. Keep headings semibold, supporting text at least 12 points, and shortcut hints consistent across Settings, welcome, and floating previews.

Share `PaneArtwork` between sidebar rows and corresponding menu commands. Each 17-point icon plays when its row is clicked or activated with the keyboard, including a second click on the same selection. Moving the pointer over rows leaves the icons still. Keep menu icons still and disable motion with Reduce Motion. Use SF Symbols for other actions.

Use a regular unified toolbar and hide the duplicate title in Settings and welcome. AppKit draws and tracks the three standard buttons, including their inactive state, hover symbols, zoom menu, clicks and full-screen behavior. Keep the sidebar material continuous behind the buttons.

Verify the packaged executable with `xcrun vtool -show-build`. The linked SDK determines which AppKit design is available. A build targeting macOS 14 can adopt the macOS 26 design on Tahoe when linked with the newer SDK. Inspect an active packaged window because a test host can use a different SDK or inactive buttons.

Keep the navigation column at 216 points. Anchor content below the AppKit toolbar, with the pane title, summary and settings sharing the same leading edge. Use 30 points of horizontal padding in the main column and 18 in narrow inspectors. Separate rows with one physical pixel. Put choices at the trailing edge beside their labels and allow long explanations to wrap. Stack only if the control would crowd its label. Apps retains a resizable list with the selected app's details always visible when there are matches.

Verify the built window in both appearances, at its minimum and normal sizes. Exercise long panes, search and keyboard navigation. The Mac workflow renders the test window with fictional activity, a sample profile and fixed app identifiers. Review motion, VoiceOver and live typing separately.

## Menu bar and typing

Keep the status header short enough to scan while writing. Use the native menu for actions and refresh its commands when it opens. Download progress can change in the header without rebuilding the menu under the keyboard selection.

In builds with an update feed, show Check for Updates directly below the status header. Change that row in place to show a newly available version, add the accent dot to the closed status button, and announce the version in its accessible label. A known update survives relaunch and network failures while automatic checks are enabled. The command opens About. Starting an installation requires a separate click.

Match the host app’s type and baseline for inline suggestions. Reserve glass for floating choices, search and the writing sample. Use the system material fallback on macOS 14 and 15. Respect Reduce Transparency and Reduce Motion. Key hints should reflect remapped keys and apps that reserve Tab. A notice should never look like a suggestion that can be accepted.

Keep selections clear. Automatic uses inline text on a clear line and a bubble only for a word after the cursor on that line. A slow caret can delay placement. If the full suggestion cannot fit, try a complete word prefix and limit acceptance to what is visible. With no reliable position or space for a word, skip inline display. Bubble only also uses a bubble at the end of a line. Position eligible bubbles near the caret or, when unavailable, near the window. Hide previews anchored outside the usable display. Text mirror adds the current line. Register acceptance keys only while the matching suggestion is visible. Automatic numbered alternatives need a visible bubble and at least two distinct choices. The alternatives shortcut works independently.

## Native review

Run `swift test` on macOS with Xcode. The layout tests exercise pane selection and search bounds at 780 × 540, 860 × 620 and 1000 × 672 in Aqua and Dark Aqua. Check the following interactions in the built app as well.

- Open Dashboard from the menu. Compare seven and thirty days, select individual dates, and confirm accepting a suggestion updates today's counts. Pause in the banner and resume from the menu.
- With a test update available, inspect the closed menu icon and VoiceOver label. Click the dot and choose Update Available. Verify that About opens without starting a download.
- Open Settings with ⌘, and search with ⌘F. Try “Model”, “history erase”, a missing result and Escape. Follow a menu link while filtering, then close and reopen Settings.
- Compare menu and sidebar text and icon weight. Check the standard window buttons as a group. Move across sidebar rows without triggering animation, click a row twice and select with the arrow keys. Rapidly open and close Settings, then repeat with Reduce Motion.
- Check the welcome window before and after granting Accessibility. Continue to Setup with Screen Recording off. Check a model download, cancellation, retry and the loaded name.
- Inspect the menu with suggestions off, paused globally and paused in one app. Check a long model name and keyboard navigation during a download.
- In a test document, compare inline text, a mid-line bubble, word alternatives, emoji tones and a macro. Try remapping accept, reserving Tab for the app, and moving to a display to the left of the primary screen.
- Resize the Apps list, inspect a saved app after it quits and check both website forms. Repeat with reduced transparency and motion, including the text mirror.
