# Lectern library schema 4

Schema 4 removes generated card sets. A lecture has its cards and nothing else decides which of them count. Everything not listed here is unchanged from [schema 3](Storage-v3.md).

- `card_sets` and `card_membership` are gone, along with the set selection saved in `lecture_preferences`.
- The first open of a schema 3 library by this version upgrades it in one transaction. Older apps, CLIs and MCP helpers reject schema 4, so update them together.
- Before the upgrade, the untouched database is copied to `Upgrade Backups/library-schema-3-<hash>.sqlite` next to the `Library` folder and checked. If that fails, nothing is upgraded and the library does not open. Lectern never removes these backups. PDFs and other assets are not copied because the upgrade does not touch them.
- To go back, quit every Lectern app and helper, replace `Library/library.sqlite` with the backup, and open it with a build from before schema 4. Work done after the upgrade is not in it.
- If a lecture had one set selected, the upgrade permanently deletes the cards outside that set. Their study history stays in the event stream.
- Lectures that showed all cards or approved cards keep every card. So does a lecture whose saved set no longer exists or has no cards left.

The rules live in `LegacyCardSelection.swift` and are covered by `SQLiteMigrationTests`.
