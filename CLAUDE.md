# Silarah — instructions for Claude

Read [docs/HANDBOOK.md](docs/HANDBOOK.md) before starting work. It holds the
current status, workflow, environments and the owner's rules. Private
operational notes (accounts, test fixtures, IDs) are kept outside Git in
Claude's local memory for this project (start with `silarah-private-notes`),
or in an optional git-ignored `CLAUDE.local.md`.

## Always

- `main` is the only working branch. Branch from it, merge back into it, push.
  Releases are annotated tags `release-<versionCode>`. Only
  `expansion/us-canada` is parked; don't merge it before the India launch.
- Staging (`ykmgkrveucslglxvcyss`) first; ask the owner before any production
  change, Play Console submission or other outward-facing action.
- Root-cause fixes only. When unsure how a behaviour should work, follow
  WhatsApp, Telegram or Instagram and say which.
- Use the MCP servers first (Supabase, dart, firebase), then CLI, then browser.
- Never enter passwords or one-time codes; never print or commit secrets. The
  repository is public: no personal emails, credentials or member data.
- Store graphics and website screens never show real members.
- Release builds never include `SILARAH_PERF_LOG`; phone APKs use
  `--split-per-abi`.
- No Android emulator. On the test phone check the focused app before every
  adb tap and never toggle mobile data or airplane mode (it tethers the PC).
- Edit `site/` HTML directly (the page generators in `tool/` are historical),
  keep `llms.txt`, the sitemap and JSON-LD current, and run
  `node tool/indexnow_submit.mjs` after deploying the site.
- Talk to the owner in plain, short language and ask one decision at a time.

## Checks before handing work back

```bash
flutter analyze
flutter test
python tool/secret_scan.py
python tool/validate_supabase_migrations.py
```
