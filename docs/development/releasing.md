# Releasing

For maintainers. Versions follow [Semantic Versioning](https://semver.org). While the version starts with `0.`, a minor version may change commands or files; [CHANGELOG](../../CHANGELOG.md) says
so under **Changed**.

1. **Version.** Set `version` in `config/brand.json`, then run `scripts/rebrand.sh`. Set the same version in the install command in `README.md` and `docs/guide/install.md`.
2. **Changelog.** Move what is under *Unreleased* into a section for the version, with the date.
3. **Check.** [All checks on real devices](acceptance.md) have to pass on the commit you release, the planted bugs (A26) among them. CI has no devices that could do this for you.
4. **Build** the Android companion and the files of the release:

   ```bash
   companion/android/build.sh
   scripts/release.sh                       # dist/: archive, checksum, install.sh, Homebrew formula
   scripts/release/try.sh                   # installs them into a throw-away home folder and tries them
   DEVICE=<udid> scripts/release/try.sh     # also runs a test on that simulator
   ```

5. **Publish** (a version with `-beta` in it is a pre-release):

   ```bash
   git tag -a v0.1.0-beta.1 -m "v0.1.0-beta.1" && git push origin v0.1.0-beta.1
   gh release create v0.1.0-beta.1 dist/install.sh dist/understudy.rb dist/understudy-0.1.0-beta.1-* --prerelease --title "v0.1.0-beta.1" --notes-file <notes>
   ```

6. **Try the published command** from the README on a Mac, once.

**Signing.** The program is signed ad hoc. That is enough for `curl` and Homebrew. For a download with a browser it needs an Apple Developer ID: set `SIGN_ID` and `NOTARY_PROFILE` for
`scripts/release.sh`.

**The Android key.** `companion/android/build/debug.keystore` is made on first use and isn't in git. A companion signed with another key can't update an installed one; the driver then
removes the old one and installs the new one.

## New models

The models have a release of their own, because they change far less often than the program. To change them: install them on this Mac, update `scripts/model-lock.py` and the notices in `config/model-notices/`, raise the number, and

```bash
python3 scripts/model-lock.py            # dist/models/*.tar and config/models.lock.json
gh release create models-1 dist/models/*.tar config/model-notices/LICENSE-2.0.txt --prerelease --latest=false --title "Local models, 1" --notes-file <notes>
```

Never replace the files of a release: installed programs know their checksums. Check the licence of a model before you pass it on.
