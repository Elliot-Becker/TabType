# TabType design

Opening TabType brings up Dashboard after Accessibility is granted. Launching at login keeps the workspace in the background. The menu bar offers Dashboard and Settings separately. Command-comma returns to the last pane visited outside Dashboard.

Keep Dashboard, Statistics and Personalization visible next to the Settings disclosure. Group the remaining panes under Writing, Access & privacy, and Support. Search includes collapsed groups. Keep the interactive writing sample at the end of Setup.

## Dashboard

Show completed words and accepts since the last reset, plus typical response time for up to 500 recent suggestions. One accept means one action, including each word taken separately. Use the illustrated banner for the model state and its most useful action. Give it a solid background when Increase Contrast is enabled.

Offer seven and thirty local calendar days. Show the selected day's counts on hover or keyboard selection. Preserve the distinction between an untracked date and zero activity. Start daily counts with the first event, keep existing lifetime totals, and clear both from Statistics. Daily history contains dates and counts only.

## Appearance

Use a single system accent, monochrome icons, semantic system surfaces, and native controls. Group navigation by task, provide pane search, and give every pane a concise purpose. Keep keyboard navigation, pane restoration, Command-comma access, and all existing settings. Avoid rainbow icon tiles and decorative gradients. Privacy descriptions must distinguish local inference, retained writing, optional encrypted sync, Accessibility conversation reads, and screenshot opt-ins.

Use the current macOS menu font as the base for `InterfaceFont`. Keep headings semibold, supporting text at least 12 points, and shortcut hints consistent across Settings, welcome, and floating previews.

Share `PaneArtwork` between sidebar rows and corresponding menu commands. Each 17-point sidebar icon responds once to hover or keyboard selection, returning to rest after 720 to 1,000 ms. Let the current gesture finish before replaying it. Keep menu icons still and disable motion with Reduce Motion. Use SF Symbols for other actions.

Use standard AppKit title bars in Settings and welcome. Let macOS draw and track the three window buttons as a group, including inactive, hover, zoom, and full-screen states.

Keep the outer navigation column at 224 points and let the detail column resize with the window. Native split-view hosting shifted its header outside the content area on the tested macOS build; the ordinary stack keeps the headers inside AppKit's content layout guide without a fixed title-bar spacer. The Apps pane retains its inner resizable list.

Verify the built native window in light and dark appearances, at its minimum and normal sizes, with long panes scrolled and search/keyboard navigation exercised. Screenshots are evidence of the tested build only; they do not certify accessibility or prediction quality.

## Menu bar and typing

Keep the status header short enough to scan while writing. Use the native menu for actions and refresh its commands when it opens. Download progress can change in the header without rebuilding the menu under the keyboard selection.

When a newer release has a disk image and a checksum, show an accent dot on the status button and include the version in its accessible label. The first command below the header opens About. Downloading requires a separate click there. Keep a known update visible across relaunches and failed checks while automatic checks are enabled.

Match the host app’s type and baseline for inline suggestions. Reserve glass for floating choices, search and the writing sample. Use the system material fallback on macOS 14 and 15. Respect Reduce Transparency and Reduce Motion. Key hints should reflect remapped keys and apps that reserve Tab. A notice should never look like a suggestion that can be accepted.

## Native review

Run `swift test` on macOS with Xcode. The layout tests exercise pane selection and search bounds at 780 × 540, 860 × 620 and 1000 × 672 in Aqua and Dark Aqua. Check the following interactions in the built app as well.

- Open Dashboard from the menu. Compare seven and thirty days, select individual dates, and confirm accepting a suggestion updates today's counts. Pause in the banner and resume from the menu.
- With a test update available, inspect the closed menu icon and VoiceOver label. Click the dot and choose Update Available. Verify that About opens without starting a download.
- Open Settings with ⌘, and search with ⌘F. Try “Model”, “history erase”, a missing result and Escape. Follow a menu link while filtering, then close and reopen Settings.
- Compare menu and sidebar text and icon weight. Hover over each window button and check that the whole group responds. Check sidebar icon motion with the pointer, arrow keys, and Reduce Motion.
- Check the welcome window before and after granting Accessibility. Continue to Setup with Screen Recording off. Check a model download, cancellation, retry and the loaded name.
- Inspect the menu with suggestions off, paused globally and paused in one app. Check a long model name and keyboard navigation during a download.
- In a test document, compare inline text, the floating fallback, word alternatives, emoji tones and a macro. Try remapping accept, reserving Tab for the app, and moving to a display to the left of the primary screen.
- Resize the Apps list, inspect a saved app after it quits and check both website forms. Repeat with reduced transparency and motion, including the text mirror.
