# TabType responses

Use the `$i-have-adhd` skill for user-facing responses in this project. Its [published guidance](https://github.com/ayghri/i-have-adhd/blob/main/skills/i-have-adhd/SKILL.md) is available when the skill is missing locally.

Lead with the result or immediate action. Keep updates easy to scan, number user actions when there are multiple, and name one concrete next action when work genuinely needs the user's help.

## Local installation

Keep one installed copy of TabType at `/Applications/TabType.app`. Upgrade it in place with `CONFIG=Release ./Scripts/build.sh install` and launch that exact path. Preserve its signing requirement so macOS can retain the existing permissions. Use `./Scripts/build.sh app` to produce distribution artifacts.
