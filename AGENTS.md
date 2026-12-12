# TabType responses

Use the `$i-have-adhd` skill for user-facing responses in this project. Its [published guidance](https://github.com/ayghri/i-have-adhd/blob/main/skills/i-have-adhd/SKILL.md) is available when the skill is missing locally.

Lead with the result or immediate action. Keep updates easy to scan, number user actions when there are multiple, and name one concrete next action when work genuinely needs the user's help.

## Verification

Take as much time as needed to meet the full request and verify the quality of the result. Check the final changes together, reproduce reported problems, test the normal and edge cases, and inspect the actual macOS interface when it changes. Fix issues you find and repeat the checks. Report what was measured, anything still unverified, and the next step in plain language.

## Showcases

Use the Capture plugin for relevant TabType showcases. Check for an existing demo first and reuse it when it still shows the behavior under review. Label the revision shown. Use screenshots for layout and short videos for interactions such as accepting a suggestion. Use fictional text and verify the recording includes the suggestion overlay. Get approval before posting externally unless already authorized.

## Local installation

Keep one installed copy of TabType at `/Applications/TabType.app`. Upgrade it in place with `CONFIG=Release ./Scripts/build.sh install` and launch that exact path. Preserve its signing requirement so macOS can retain the existing permissions. Use `./Scripts/build.sh app` to produce distribution artifacts.
