# Renaming a fork

If you ship your own version, please give it your own name and ids. They live in one file.

```bash
$EDITOR config/brand.json               # change values, keep the keys
scripts/rebrand.sh                      # writes Brand.generated.swift
scripts/rebrand.sh --check              # exit 1 if anything is stale
scripts/rebrand.sh --audit Understudy   # what still says the old name
companion/android/build.sh              # the Android companion takes its package name from the same file
```

| Key | What follows by itself | What you have to do |
|---|---|---|
| `productName` | Report titles, Keychain service of `secret:` data | Make Keychain entries again under the new name |
| `version`, `tagline` | `--version`, `--help`, release files | |
| `cliName` | Name in the help texts, prefix of the environment variables | Rename the product in `Package.swift` |
| `bundleIdentifier` | Log subsystem, managed preferences, package of the Android companion | Change the ids in `companion/ios/TestHelper.xcodeproj` |
| `workDirName` | `<project>/.understudy/` | Rename the folder in projects that have one |
| `playbookExtension` | Which files count as playbooks | Rename playbooks |
| `supportDirName` | `~/Library/Application Support/<name>/` | Install the models again |

The rest is prose and examples, which `--audit` lists. The names of modules and types (`UnderstudyCore`, …) can stay; users never see them.

For the colours of the reports, see [Look of the reports](design-system.md).
